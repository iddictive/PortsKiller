import Darwin
import Foundation

/// Headless, app-owned supervisor for the native Rust `own-daemon` MCP & Board host.
/// Only launchd runs this mode; it never opens a menu item or a window.
enum MCPWorker {
    static func bundledDaemonURL() -> URL? {
        guard let exec = Bundle.main.executableURL else { return nil }
        let candidate = exec.deletingLastPathComponent().appendingPathComponent("own-daemon")
        return FileManager.default.isExecutableFile(atPath: candidate.path) ? candidate : nil
    }

    static func runAndExit() -> Never {
        let runtime = PortsKillerStorage.bridgeDirectory
        let state = PortsKillerStorage.macMCPStateDirectory
        let env = runtime.appendingPathComponent(".env")
        let fm = FileManager.default

        guard Bundle.main.bundleIdentifier == "com.md.PortsKiller",
              PortsKillerStorage.isPrivateDirectory(runtime),
              PortsKillerStorage.isPrivateDirectory(state),
              fm.fileExists(atPath: env.path),
              let daemon = bundledDaemonURL() else {
            fputs("OWN worker: native own-daemon or private state unavailable.\n", stderr)
            exit(2)
        }

        let process = Process()
        process.executableURL = daemon
        process.arguments = []
        process.currentDirectoryURL = runtime
        let home = fm.homeDirectoryForCurrentUser.path
        process.environment = [
            "HOME": home,
            "PATH": "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "en_US.UTF-8",
            "OWN_RUNTIME_DIR": runtime.path,
            "OWN_STATE_DIR": state.path,
            "GEMINI_STATE_DIR": state.path
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.standardOutput
        process.standardError = FileHandle.standardError

        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global(qos: .utility))
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global(qos: .utility))
        terminate.setEventHandler { if process.isRunning { process.terminate() } }
        interrupt.setEventHandler { if process.isRunning { process.terminate() } }
        do {
            try process.run()
        } catch {
            fputs("OWN worker: could not start native own-daemon.\n", stderr)
            exit(1)
        }
        terminate.resume()
        interrupt.resume()
        // Keep the signed app process alive as the real parent. The Rust daemon
        // stays alive when the separate GUI instance closes. launchd restarts
        // this single supervisor if its child exits unexpectedly.
        process.waitUntilExit()
        terminate.cancel()
        interrupt.cancel()
        exit(process.terminationStatus)
    }
}
