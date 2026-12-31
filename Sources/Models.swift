import Darwin
import Foundation

struct DevProcess: Identifiable, Hashable, Sendable {
    var id: String { "\(pid):\(port)" }

    let name: String
    let pid: Int32
    let parentPID: Int32
    let port: Int
    let host: String
    let executable: String
    let command: String
    let cwd: String?
    let framework: String
    let kind: ProcessKind
    let resources: ResourceUsage
    let projectID: UUID?
    let inferredRestartCommand: String?
    var identity: ProcessIdentity? = nil
    var memberPIDs: [Int32] = []

    var urlString: String {
        "http://localhost:\(port)"
    }

    var canRestart: Bool {
        projectID != nil || inferredRestartCommand != nil
    }

    var canStop: Bool {
        stopUnavailableReason == nil
    }

    var stopUnavailableReason: String? {
        if kind == .system { return "System processes are read-only." }
        guard pid > 1, pid != getpid(), identity?.ownerUID == getuid() else {
            return "This listener could not be verified for a safe stop."
        }
        return nil
    }

    var inferredRestartProject: ManualProject? {
        guard projectID == nil, let cwd, let command = inferredRestartCommand else { return nil }
        return ManualProject(name: name, cwd: cwd, command: command, port: port)
    }
}

enum ProcessViewMode: String, CaseIterable, Identifiable, Sendable {
    case dev
    case agents
    case all
    case activity

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dev: return "Dev"
        case .agents: return "Agents"
        case .all: return "Ports"
        case .activity: return "Activity"
        }
    }
}

struct ActivityProcess: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let detail: String
    let command: String
    let kind: ActivityProcessKind
    let resources: ResourceUsage
    let processCount: Int
    let targetPIDs: [Int32]
    let identity: ProcessIdentity?
    let canStop: Bool
    var projectContext: String? = nil
    var executablePath: String? = nil

    var primaryPID: Int32? {
        targetPIDs.first
    }
}

enum ActivityProcessKind: String, Hashable, Sendable {
    case simulator
    case application
    case developerTool
    case system
    case other

    var title: String {
        switch self {
        case .simulator: return "Simulator"
        case .application: return "App"
        case .developerTool: return "Dev Tool"
        case .system: return "System"
        case .other: return "Process"
        }
    }
}

enum ProcessKind: String, Hashable, Sendable {
    case dev
    case jsTool
    case localService
    case desktopApp
    case system
    case unknown

    var title: String {
        switch self {
        case .dev: return "Dev"
        case .jsTool: return "JS Tool"
        case .localService: return "Service"
        case .desktopApp: return "App"
        case .system: return "System"
        case .unknown: return "Unknown"
        }
    }

    var sortPriority: Int {
        switch self {
        case .unknown: return 0
        case .dev: return 1
        case .jsTool: return 2
        case .localService: return 3
        case .desktopApp: return 4
        case .system: return 5
        }
    }
}

struct ResourceUsage: Hashable, Sendable {
    let cpuPercent: Double
    let memoryBytes: UInt64
    let uptime: String

    static let empty = ResourceUsage(cpuPercent: 0, memoryBytes: 0, uptime: "-")

    var memoryMegabytes: Double {
        Double(memoryBytes) / 1_048_576
    }
}

struct SystemResourceUsage: Hashable, Sendable {
    let cpuPercent: Double?
    let memoryUsedBytes: UInt64
    let memoryTotalBytes: UInt64
    let swap: SwapUsage?
    let battery: BatteryUsage?

    init(cpuPercent: Double?, memoryUsedBytes: UInt64, memoryTotalBytes: UInt64,
         swap: SwapUsage?, battery: BatteryUsage? = nil) {
        self.cpuPercent = cpuPercent
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
        self.swap = swap
        self.battery = battery
    }

    static let unavailable = SystemResourceUsage(
        cpuPercent: nil,
        memoryUsedBytes: 0,
        memoryTotalBytes: ProcessInfo.processInfo.physicalMemory,
        swap: nil
    )

    var memoryPercent: Double {
        guard memoryTotalBytes > 0 else { return 0 }
        return min(Double(memoryUsedBytes) / Double(memoryTotalBytes) * 100, 100)
    }
}

struct BatteryUsage: Hashable, Sendable {
    enum PowerSource: Hashable, Sendable {
        case ac
        case battery
        case unknown
    }

    let percent: Int
    let powerSource: PowerSource
    let isCharging: Bool?

    /// A compact label for the fixed-width sidebar. AC power does not imply
    /// charging (e.g. optimized charging may hold the battery at 80%).
    var compactValue: String {
        if isCharging == true { return "\(percent)% Charging" }
        if powerSource == .ac { return "\(percent)% AC" }
        return "\(percent)%"
    }

    var statusDescription: String {
        var parts = ["Battery \(percent)%"]
        switch powerSource {
        case .ac: parts.append("AC power")
        case .battery: parts.append("on battery")
        case .unknown: parts.append("power source unknown")
        }
        if let isCharging { parts.append(isCharging ? "charging" : "not charging") }
        else { parts.append("charging status unknown") }
        return parts.joined(separator: ", ")
    }
}

struct SwapUsage: Hashable, Sendable {
    let usedBytes: UInt64
    let totalBytes: UInt64

    var isActive: Bool {
        usedBytes > 0
    }
}

struct ManualProject: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var cwd: String
    var command: String
    var port: Int

    init(id: UUID = UUID(), name: String, cwd: String, command: String, port: Int) {
        self.id = id
        self.name = name
        self.cwd = cwd
        self.command = command
        self.port = port
    }
}

struct ProcessSnapshot {
    let pid: Int32
    let parentPID: Int32
    let ownerUID: UInt32
    let executable: String
    let command: String
    let resources: ResourceUsage
}

struct ListeningPort {
    let pid: Int32
    let executable: String
    let port: Int
    let host: String
}
