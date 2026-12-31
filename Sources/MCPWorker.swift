import Darwin
import Foundation

/// Headless, app-owned supervisor for the private Mac MCP installation.
/// Only launchd runs this mode; it never opens a menu item or a window.
enum MCPWorker {
    static func runAndExit() -> Never {
        let runtime = PortsKillerStorage.bridgeDirectory
        let state = PortsKillerStorage.macMCPStateDirectory
        let python = runtime.appendingPathComponent(".venv/bin/python")
        let server = runtime.appendingPathComponent("server.py")
        let env = runtime.appendingPathComponent(".env")
        let fm = FileManager.default

        guard Bundle.main.bundleIdentifier == "com.md.PortsKiller",
              PortsKillerStorage.isPrivateDirectory(runtime),
              PortsKillerStorage.isPrivateDirectory(state),
              fm.isExecutableFile(atPath: python.path),
              fm.fileExists(atPath: server.path),
              fm.fileExists(atPath: env.path) else {
            fputs("Mac MCP worker: private installation unavailable.\n", stderr)
            exit(2)
        }

        let process = Process()
        process.executableURL = python
        process.arguments = [server.path]
        process.currentDirectoryURL = runtime
        let home = fm.homeDirectoryForCurrentUser.path
        process.environment = [
            "HOME": home,
            "PATH": "\(home)/.local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "en_US.UTF-8",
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
            fputs("Mac MCP worker: could not start the interpreter.\n", stderr)
            exit(1)
        }
        terminate.resume()
        interrupt.resume()
        // Keep the signed app process alive as the real parent. The bridge
        // stays alive when the separate GUI instance closes. launchd restarts
        // this single supervisor if its child exits unexpectedly.
        process.waitUntilExit()
        terminate.cancel()
        interrupt.cancel()
        exit(process.terminationStatus)
    }
}
