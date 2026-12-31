import AppKit
import Combine
import Foundation

@MainActor
final class GitHubUpdater: ObservableObject {
    static let shared = GitHubUpdater()

    private let repo = "iddictive/PortsKiller"
    private let defaults = UserDefaults.standard
    private let automaticChecksKey = "GitHubUpdater.automaticallyChecksForUpdates"
    private let automaticDownloadsKey = "GitHubUpdater.automaticallyDownloadsUpdates"

    let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.12.0"
    let isAvailable = GitHubUpdater.isAvailable(bundleIdentifier: Bundle.main.bundleIdentifier, bundleURL: Bundle.main.bundleURL)
    private var manualFeedbackRequested = false
    private var releaseNotes: [String] = []

    nonisolated static func isAvailable(bundleIdentifier: String?, bundleURL: URL) -> Bool {
        bundleIdentifier == "com.md.PortsKiller" && bundleURL.standardizedFileURL.path == "/Applications/PortsKiller.app"
    }

    @Published var automaticallyChecksForUpdates: Bool {
        didSet {
            defaults.set(automaticallyChecksForUpdates, forKey: automaticChecksKey)
            if !automaticallyChecksForUpdates {
                automaticallyDownloadsUpdates = false
            }
        }
    }

    @Published var automaticallyDownloadsUpdates: Bool {
        didSet {
            defaults.set(automaticallyDownloadsUpdates, forKey: automaticDownloadsKey)
        }
    }

    @Published var isChecking = false
    @Published var updateAvailable = false
    @Published var latestVersion: String?
    @Published var downloadURL: URL?
    @Published var isDownloading = false
    @Published var downloadProgress: Double = 0
    @Published var error: String?

    private var downloadTask: URLSessionDownloadTask?
    private var observation: NSKeyValueObservation?

    private init() {
        automaticallyChecksForUpdates = defaults.object(forKey: automaticChecksKey) as? Bool ?? true
        automaticallyDownloadsUpdates = defaults.object(forKey: automaticDownloadsKey) as? Bool ?? false
    }

    func checkForUpdates(manual: Bool = false) {
        guard isAvailable else {
            if manual {
                _ = runUpdaterAlert(messageText: "Updates unavailable", informativeText: "Open the installed PortsKiller app in Applications to check for updates.", primaryButtonTitle: "OK")
            }
            return
        }
        if manual { manualFeedbackRequested = true }
        guard !isChecking else { return }
        guard manual || automaticallyChecksForUpdates else { return }

        isChecking = true
        error = nil

        Task { [weak self] in
            guard let self else { return }

            do {
                let release = try await latestRelease()
                let latest = release.tagName.trimmingCharacters(in: CharacterSet(charactersIn: "v"))
                latestVersion = latest
                updateAvailable = compareVersions(current: currentVersion, latest: latest)
                downloadURL = updateAvailable ? release.dmgAssetURL : nil
                guard !updateAvailable || downloadURL != nil else { throw UpdaterError.missingAsset }
                releaseNotes = UpdateReleaseNotes.summaryLines(from: release.body ?? "")
                if releaseNotes.isEmpty {
                    releaseNotes = await changelogNotes(tag: release.tagName, version: latest)
                }
                let showFeedback = manualFeedbackRequested
                manualFeedbackRequested = false
                isChecking = false

                if updateAvailable {
                    if showFeedback {
                        showUpdateAlert(version: latest)
                    } else if automaticallyDownloadsUpdates {
                        startDownload()
                    }
                } else if showFeedback {
                    _ = runUpdaterAlert(
                        messageText: "PortsKiller is up to date",
                        informativeText: withReleaseNotes("Installed version \(currentVersion) is the latest version."),
                        primaryButtonTitle: "OK"
                    )
                }
            } catch {
                self.error = error.localizedDescription
                updateAvailable = false
                downloadURL = nil
                isChecking = false
                let showFeedback = manualFeedbackRequested
                manualFeedbackRequested = false
                if showFeedback {
                    _ = runUpdaterAlert(messageText: "Couldn’t check for updates", informativeText: error.localizedDescription, primaryButtonTitle: "OK")
                }
            }

            isChecking = false
        }
    }

    func startDownload() {
        guard isAvailable else { return }
        guard let downloadURL, !isDownloading else { return }

        isDownloading = true
        downloadProgress = 0
        error = nil

        downloadTask = URLSession.shared.downloadTask(with: downloadURL) { [weak self] localURL, response, downloadError in
            // URLSession removes its temporary file when this callback returns.
            // Preserve it before crossing to the main actor.
            let downloadedFile: Result<URL, Error> = Result {
                if let downloadError { throw downloadError }
                guard let localURL, (response as? HTTPURLResponse)?.statusCode == 200 else {
                    throw UpdaterError.downloadFailed
                }
                let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("PortsKillerUpdate.dmg")
                if FileManager.default.fileExists(atPath: tempURL.path) {
                    try FileManager.default.removeItem(at: tempURL)
                }
                try FileManager.default.copyItem(at: localURL, to: tempURL)
                return tempURL
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isDownloading = false
                self.observation = nil

                do {
                    let tempURL = try downloadedFile.get()
                    self.performInstallation(dmgPath: tempURL.path)
                } catch {
                    self.error = error.localizedDescription
                }
            }
        }

        observation = downloadTask?.progress.observe(\.fractionCompleted) { [weak self] progress, _ in
            Task { @MainActor [weak self] in
                self?.downloadProgress = progress.fractionCompleted
            }
        }

        downloadTask?.resume()
    }

    private func latestRelease() async throws -> GitHubRelease {
        let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!
        var request = URLRequest(url: url)
        request.setValue("PortsKillerUpdater", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode)
        else {
            throw UpdaterError.latestReleaseUnavailable
        }

        return try JSONDecoder().decode(GitHubRelease.self, from: data)
    }

    private func compareVersions(current: String, latest: String) -> Bool {
        latest.compare(current, options: .numeric) == .orderedDescending
    }

    private func changelogNotes(tag: String, version: String) async -> [String] {
        guard let tag = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://raw.githubusercontent.com/\(repo)/\(tag)/CHANGELOG.md") else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let markdown = String(data: data, encoding: .utf8) else { return [] }
        return UpdateReleaseNotes.releaseNotes(from: markdown, version: version)
    }

    private func withReleaseNotes(_ base: String) -> String {
        guard !releaseNotes.isEmpty else { return base }
        return base + "\n\nWhat’s new:\n" + releaseNotes.map { "• " + $0 }.joined(separator: "\n")
    }

    private func showUpdateAlert(version: String) {
        let response = runUpdaterAlert(
            messageText: "Update Available",
            informativeText: withReleaseNotes("PortsKiller \(version) is available. Download and install it now?"),
            primaryButtonTitle: "Download & Install",
            secondaryButtonTitle: "Later"
        )

        if response == .alertFirstButtonReturn {
            startDownload()
        }
    }

    private func performInstallation(dmgPath: String) {
        let response = runUpdaterAlert(
            messageText: "Installation Ready",
            informativeText: withReleaseNotes("PortsKiller will close, install the downloaded update, and relaunch."),
            primaryButtonTitle: "Install & Relaunch",
            secondaryButtonTitle: "Later"
        )

        if response == .alertFirstButtonReturn {
            runInstallScript(dmgPath: dmgPath)
        }
    }

    @discardableResult
    private func runUpdaterAlert(
        messageText: String,
        informativeText: String,
        primaryButtonTitle: String,
        secondaryButtonTitle: String? = nil
    ) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = messageText
        alert.informativeText = informativeText
        alert.icon = updaterAlertIcon()

        let primaryButton = alert.addButton(withTitle: primaryButtonTitle)
        primaryButton.keyEquivalent = "\r"

        if let secondaryButtonTitle {
            let secondaryButton = alert.addButton(withTitle: secondaryButtonTitle)
            secondaryButton.keyEquivalent = "\u{1b}"
        }

        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal()
    }

    private func updaterAlertIcon() -> NSImage? {
        if let appIcon = NSApp.applicationIconImage, appIcon.isValid {
            return sizedAlertIcon(appIcon)
        }

        guard let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
              let icon = NSImage(contentsOf: iconURL)
        else { return nil }

        return sizedAlertIcon(icon)
    }

    private func sizedAlertIcon(_ icon: NSImage) -> NSImage {
        guard let copy = icon.copy() as? NSImage else { return icon }
        copy.size = NSSize(width: 64, height: 64)
        return copy
    }

    private func runInstallScript(dmgPath: String) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let expectedVersion = latestVersion ?? ""
        guard expectedVersion.range(of: #"^\d+(?:\.\d+)+$"#, options: .regularExpression) != nil else {
            error = "Invalid update version."
            return
        }
        let script = """
        set -eu
        logPath="/tmp/PortsKillerUpdate.log"
        appPath="/Applications/PortsKiller.app"
        mountPath="/tmp/portskiller_update"
        stagedAppPath="/tmp/PortsKiller.updated.app"
        backupAppPath="/tmp/PortsKiller.previous.app"
        dmgPath="\(dmgPath)"
        expectedVersion="\(expectedVersion)"
        executableName="PortsKiller"
        executablePath="$appPath/Contents/MacOS/$executableName"
        ownerUID="$(/usr/bin/id -u)"
        workerLabel="com.iddictive.gemini-mac-mcp"
        workerDomain="gui/$ownerUID"
        workerTarget="$workerDomain/$workerLabel"
        workerPlist="$HOME/Library/LaunchAgents/$workerLabel.plist"
        workerSuspended=0
        workerPlistHash=""
        needsRollback=0

        exec >> "$logPath" 2>&1

        log() {
            printf '%s %s\\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*"
        }

        # Distinguish the installed user-facing GUI from its background
        # worker and other same-named binaries/CLI invocations.
        gui_pids() {
            /bin/ps -ww -axo pid=,uid=,command= | /usr/bin/awk -v owner="$ownerUID" -v exe="$executablePath" '
                $2 == owner {
                    pid=$1
                    sub(/^[[:space:]]*[0-9]+[[:space:]]+[0-9]+[[:space:]]+/, "", $0)
                    if ($0 == exe) { print pid; next }
                    if (index($0, exe " ") != 1) next
                    arg=substr($0, length(exe)+2)
                    if (arg == "--show-agents" || arg == "--show-gemini-bridge" || arg ~ /^-psn_[0-9_]+$/) print pid
                }'
        }

        worker_pids() {
            /bin/ps -ww -axo pid=,uid=,command= | /usr/bin/awk -v owner="$ownerUID" -v exe="$executablePath" '
                $2 == owner {
                    pid=$1
                    sub(/^[[:space:]]*[0-9]+[[:space:]]+[0-9]+[[:space:]]+/, "", $0)
                    if ($0 == exe " --run-mcp-worker") print pid
                }'
        }

        stop_gui() {
            for guiPID in $(gui_pids); do
                if gui_pids | /usr/bin/grep -qx "$guiPID"; then
                    kill -TERM "$guiPID" 2>/dev/null || true
                fi
            done
            for _ in {1..30}; do
                [ -z "$(gui_pids)" ] && return 0
                sleep 0.1
            done
            log "Cannot replace the app while its GUI is still running"
            return 1
        }

        managed_worker_plist() {
            [ -f "$workerPlist" ] && [ ! -L "$workerPlist" ] || return 1
            [ "$(/usr/bin/stat -f '%u' "$workerPlist")" = "$ownerUID" ] || return 1
            [ "$(/usr/libexec/PlistBuddy -c 'Print :Label' "$workerPlist" 2>/dev/null)" = "$workerLabel" ] || return 1
            [ "$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$workerPlist" 2>/dev/null)" = "$executablePath" ] || return 1
            [ "$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:1' "$workerPlist" 2>/dev/null)" = "--run-mcp-worker" ] || return 1
            if /usr/libexec/PlistBuddy -c 'Print :ProgramArguments:2' "$workerPlist" >/dev/null 2>&1; then return 1; fi
            plistProgram="$(/usr/libexec/PlistBuddy -c 'Print :Program' "$workerPlist" 2>/dev/null || true)"
            [ -z "$plistProgram" ] || [ "$plistProgram" = "$executablePath" ]
        }

        # Verify the loaded launchd job, not merely its plist or process name.
        # Output only its PID (0 for a loaded but currently idle worker).
        loaded_worker_pid() {
            jobPath="$(/bin/launchctl print "$workerTarget" 2>/dev/null | /usr/bin/awk '
                /^[[:space:]]+path = / {
                    sub(/^[[:space:]]+path = /, "", $0); print; exit
                }')"
            [ "$jobPath" = "$workerPlist" ] || return 1
            /bin/launchctl list "$workerLabel" 2>/dev/null | /usr/bin/awk -v label="$workerLabel" -v exe="$executablePath" '
                BEGIN { pid=0; n=0; inargs=0; labelok=0; programok=0; argsok=0 }
                {
                    line=$0; sub(/^[[:space:]]+/, "", line); sub(/[[:space:]]+$/, "", line)
                    q=sprintf("%c", 34)
                    if (line == q "Label" q " = " q label q ";") labelok=1
                    if (line == q "Program" q " = " q exe q ";") programok=1
                    if (line ~ /^"PID" = [0-9]+;$/) { split(line, parts, " "); pid=parts[3]+0 }
                    if (line == q "ProgramArguments" q " = (") { inargs=1; next }
                    if (inargs && line == ");") { inargs=0; argsok=(n==2 && a==q exe q ";" && b==q "--run-mcp-worker" q ";"); next }
                    if (inargs) { n++; if (n==1) a=line; if (n==2) b=line }
                }
                END { if (labelok && programok && argsok && !inargs) print pid; else exit 1 }'
        }

        worker_plist_hash() {
            /usr/bin/shasum -a 256 "$workerPlist" | /usr/bin/awk '{print $1}'
        }

        suspend_worker() {
            if ! managed_worker_plist; then
                [ -z "$(worker_pids)" ] || { log "Unverified worker is running; update deferred"; return 1; }
                return 0
            fi
            if ! /bin/launchctl print "$workerTarget" >/dev/null 2>&1; then
                [ -z "$(worker_pids)" ] || { log "Worker is not owned by the managed LaunchAgent; update deferred"; return 1; }
                return 0
            fi
            if ! workerPID="$(loaded_worker_pid)"; then
                log "Loaded worker could not be verified; update deferred"
                return 1
            fi
            runningWorkerPIDs="$(worker_pids)"
            if { [ "$workerPID" = "0" ] && [ -n "$runningWorkerPIDs" ]; } ||
               { [ "$workerPID" != "0" ] && [ "$runningWorkerPIDs" != "$workerPID" ]; }; then
                log "Worker processes do not exclusively match the loaded LaunchAgent; update deferred"
                return 1
            fi
            workerPlistHash="$(worker_plist_hash)"
            [ -n "$workerPlistHash" ] || return 1
            # A loaded idle job must also be quiesced: launchd may start it
            # while the application bundle is being replaced.
            if ! /bin/launchctl bootout "$workerTarget"; then
                # If launchd removed the job despite the reported error, the
                # exit handler must restore that job instead of losing access.
                if ! /bin/launchctl print "$workerTarget" >/dev/null 2>&1; then workerSuspended=1; fi
                return 1
            fi
            workerSuspended=1
            for _ in {1..40}; do
                [ -z "$(worker_pids)" ] && return 0
                sleep 0.1
            done
            log "Managed worker did not exit; update deferred"
            return 1
        }

        resume_worker() {
            [ "$workerSuspended" = "1" ] || return 0
            managed_worker_plist || { log "Worker plist changed; cannot resume automatically"; return 1; }
            [ "$(worker_plist_hash)" = "$workerPlistHash" ] || { log "Worker plist changed; cannot resume automatically"; return 1; }
            if ! /bin/launchctl print "$workerTarget" >/dev/null 2>&1; then
                /bin/launchctl bootstrap "$workerDomain" "$workerPlist" || return 1
            fi
            for _ in {1..40}; do
                if workerPID="$(loaded_worker_pid)" && [ "$workerPID" != "0" ] && worker_pids | /usr/bin/grep -qx "$workerPID"; then
                    workerSuspended=0
                    log "Managed worker resumed"
                    return 0
                fi
                sleep 0.25
            done
            log "Managed worker did not relaunch"
            return 1
        }

        rollback() {
            log "Rolling back to previous app"
            if [ ! -d "$backupAppPath" ]; then
                log "Rollback skipped: backup missing"
                return 1
            fi
            # A failed post-install worker resume may have loaded the same job.
            # Quiesce only that exact job before restoring its old executable.
            if [ "$workerSuspended" = "1" ] && /bin/launchctl print "$workerTarget" >/dev/null 2>&1; then
                managed_worker_plist && [ "$(worker_plist_hash)" = "$workerPlistHash" ] && loaded_worker_pid >/dev/null || return 1
                /bin/launchctl bootout "$workerTarget" || return 1
                for _ in {1..40}; do
                    [ -z "$(worker_pids)" ] && break
                    sleep 0.1
                done
                [ -z "$(worker_pids)" ] || return 1
            fi
            stop_gui || return 1
            rm -rf "$appPath" || return 1
            ditto "$backupAppPath" "$appPath" || return 1
            codesign --verify --deep --strict "$appPath" || return 1
            open "$appPath" || return 1
            log "Rollback restored previous app"
        }

        finish() {
            status=$?
            trap - EXIT
            set +e
            if [ "$status" -ne 0 ] && [ "$needsRollback" = "1" ]; then
                rollback || { log "Rollback incomplete; previous app backup retained"; status=1; }
            fi
            if [ "$workerSuspended" = "1" ]; then
                if codesign --verify --deep --strict "$appPath" && resume_worker; then
                    log "Managed worker restored"
                else
                    log "Managed worker needs attention"
                    status=1
                fi
            fi
            hdiutil detach "$mountPath" -quiet 2>/dev/null || true
            rm -rf "$mountPath" "$stagedAppPath"
            exit "$status"
        }
        trap finish EXIT

        log "Starting update install"
        while kill -0 \(pid) 2>/dev/null; do sleep 0.1; done

        rm -rf "$mountPath" "$stagedAppPath"
        mkdir -p "$mountPath"
        hdiutil attach "$dmgPath" -mountpoint "$mountPath" -nobrowse -quiet

        sourceAppPath="$mountPath/PortsKiller.app"
        if [ ! -x "$sourceAppPath/Contents/MacOS/$executableName" ]; then
            log "Staged app is missing executable"
            exit 1
        fi

        ditto "$sourceAppPath" "$stagedAppPath"
        xattr -rc "$stagedAppPath" || true
        codesign --verify --deep --strict "$stagedAppPath"

        stagedBundleID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$stagedAppPath/Contents/Info.plist" 2>/dev/null || true)"
        if [ "$stagedBundleID" != "com.md.PortsKiller" ]; then
            log "Staged app has unexpected bundle identifier: $stagedBundleID"
            exit 1
        fi

        stagedVersion="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$stagedAppPath/Contents/Info.plist" 2>/dev/null || true)"
        if [ -z "$stagedVersion" ]; then
            log "Staged app version is missing"
            exit 1
        fi
        if [ -n "$expectedVersion" ] && [ "$stagedVersion" != "$expectedVersion" ]; then
            log "Staged app version $stagedVersion does not match expected $expectedVersion"
            exit 1
        fi

        stop_gui
        suspend_worker

        rm -rf "$backupAppPath"
        if [ -d "$appPath" ]; then
            ditto "$appPath" "$backupAppPath"
            needsRollback=1
        fi

        rm -rf "$appPath"
        ditto "$stagedAppPath" "$appPath"
        codesign --verify --deep --strict "$appPath"
        installedVersion="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$appPath/Contents/Info.plist" 2>/dev/null || true)"
        [ "$installedVersion" = "$stagedVersion" ] || { log "Installed version verification failed"; exit 1; }
        log "Installed version $stagedVersion"

        open "$appPath"
        smokePassed=0
        for _ in {1..30}; do
            sleep 0.5
            if [ -n "$(gui_pids)" ]; then
                sleep 3
                if [ -n "$(gui_pids)" ]; then
                    smokePassed=1
                    break
                fi
            fi
        done

        if [ "$smokePassed" != "1" ]; then
            log "Smoke launch failed"
            exit 1
        fi

        resume_worker
        needsRollback=0
        rm -rf "$backupAppPath"
        log "Update install succeeded"
        """

        do {
            try launchDetachedShellScript(script)
            NSApp.terminate(nil)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func launchDetachedShellScript(_ script: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", script]
        try process.run()
    }
}

struct GitHubRelease: Decodable {
    let tagName: String
    let assets: [GitHubReleaseAsset]
    let body: String?

    var dmgAssetURL: URL? {
        assets.first { asset in
            asset.name.hasSuffix(".dmg") && asset.name.localizedCaseInsensitiveContains("PortsKiller")
        }?.browserDownloadURL
    }

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case assets
        case body
    }
}

struct GitHubReleaseAsset: Decodable {
    let name: String
    let browserDownloadURL: URL

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
    }
}

private enum UpdaterError: LocalizedError {
    case latestReleaseUnavailable
    case missingAsset
    case downloadFailed

    var errorDescription: String? {
        switch self {
        case .latestReleaseUnavailable:
            return "Latest release is unavailable."
        case .missingAsset:
            return "The release does not include a PortsKiller DMG."
        case .downloadFailed:
            return "The update could not be downloaded."
        }
    }
}
