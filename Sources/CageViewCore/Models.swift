import Foundation

// MARK: - Errors

public enum CageViewError: Error, LocalizedError, Equatable {
    case invalidProfile(String)
    case commandNotFound(String)
    case executionFailed(String)
    case timeoutExceeded(seconds: Double)
    case ioError(String)
    case invalidArgument(String)

    public var errorDescription: String? {
        switch self {
        case .invalidProfile(let msg):
            return "Invalid sandbox profile: \(msg)"
        case .commandNotFound(let cmd):
            return "Command not found or not executable: \(cmd)"
        case .executionFailed(let msg):
            return "Sandbox execution failed: \(msg)"
        case .timeoutExceeded(let seconds):
            return String(format: "Process exceeded timeout limit of %.1fs and was terminated.", seconds)
        case .ioError(let msg):
            return "I/O error: \(msg)"
        case .invalidArgument(let msg):
            return "Invalid argument: \(msg)"
        }
    }
}

// MARK: - Namespaces

public enum NamespaceKind: String, Codable, CaseIterable, Sendable {
    case pid
    case net
    case mnt
    case ipc
    case uts
    case user
    case cgroup
    case time

    public var displayName: String {
        switch self {
        case .pid: return "PID"
        case .net: return "NET"
        case .mnt: return "MNT"
        case .ipc: return "IPC"
        case .uts: return "UTS"
        case .user: return "USER"
        case .cgroup: return "CGRP"
        case .time: return "TIME"
        }
    }

    public var summary: String {
        switch self {
        case .pid: return "Process ID tree isolation"
        case .net: return "Network stack, interfaces & ports"
        case .mnt: return "Filesystem mount table isolation"
        case .ipc: return "System V IPC & POSIX message queues"
        case .uts: return "Hostname & NIS domain isolation"
        case .user: return "UID/GID privilege mapping"
        case .cgroup: return "Control group root view"
        case .time: return "Monotonic & boottime clock offsets"
        }
    }
}

public struct NamespaceInfo: Codable, Equatable, Hashable, Sendable {
    public var kind: NamespaceKind
    public var id: String
    public var label: String

    public init(kind: NamespaceKind, id: String, label: String = "") {
        self.kind = kind
        self.id = id
        self.label = label.isEmpty ? "\(kind.rawValue):[\(id)]" : label
    }
}

// MARK: - Cgroups

public struct CgroupLimits: Codable, Equatable, Sendable {
    public var cpuQuotaPercent: Double?     // e.g. 200.0 = 2 cores
    public var memoryMaxBytes: Int64?       // nil = max / unlimited
    public var pidsMax: Int?                // nil = max / unlimited
    public var ioWeight: Int?               // 1...10000

    public init(
        cpuQuotaPercent: Double? = nil,
        memoryMaxBytes: Int64? = nil,
        pidsMax: Int? = nil,
        ioWeight: Int? = nil
    ) {
        self.cpuQuotaPercent = cpuQuotaPercent
        self.memoryMaxBytes = memoryMaxBytes
        self.pidsMax = pidsMax
        self.ioWeight = ioWeight
    }
}

public struct CgroupUsage: Codable, Equatable, Sendable {
    public var cpuPercent: Double
    public var memoryBytes: Int64
    public var pidsCurrent: Int
    public var ioReadBytesPerSec: Int64
    public var ioWriteBytesPerSec: Int64

    public init(
        cpuPercent: Double = 0,
        memoryBytes: Int64 = 0,
        pidsCurrent: Int = 0,
        ioReadBytesPerSec: Int64 = 0,
        ioWriteBytesPerSec: Int64 = 0
    ) {
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.pidsCurrent = pidsCurrent
        self.ioReadBytesPerSec = ioReadBytesPerSec
        self.ioWriteBytesPerSec = ioWriteBytesPerSec
    }
}

public struct ProcessEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: Int { pid }
    public var pid: Int
    public var ppid: Int
    public var user: String
    public var command: String
    public var cpuPercent: Double
    public var memoryBytes: Int64
    public var cgroupPath: String
    public var namespaces: [NamespaceInfo]
    public var state: String

    public init(
        pid: Int,
        ppid: Int,
        user: String,
        command: String,
        cpuPercent: Double,
        memoryBytes: Int64,
        cgroupPath: String,
        namespaces: [NamespaceInfo] = [],
        state: String = "R"
    ) {
        self.pid = pid
        self.ppid = ppid
        self.user = user
        self.command = command
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.cgroupPath = cgroupPath
        self.namespaces = namespaces
        self.state = state
    }
}

public final class CgroupNode: Codable, Identifiable, @unchecked Sendable {
    public var id: String { path }
    public var name: String
    public var path: String
    public var version: Int
    public var controllers: [String]
    public var limits: CgroupLimits
    public var usage: CgroupUsage
    public var processes: [ProcessEntry]
    public var children: [CgroupNode]
    public var isSynthetic: Bool

    public init(
        name: String,
        path: String,
        version: Int = 2,
        controllers: [String] = ["cpu", "memory", "io", "pids"],
        limits: CgroupLimits = CgroupLimits(),
        usage: CgroupUsage = CgroupUsage(),
        processes: [ProcessEntry] = [],
        children: [CgroupNode] = [],
        isSynthetic: Bool = false
    ) {
        self.name = name
        self.path = path
        self.version = version
        self.controllers = controllers
        self.limits = limits
        self.usage = usage
        self.processes = processes
        self.children = children
        self.isSynthetic = isSynthetic
    }

    public func totalNodeCount() -> Int {
        1 + children.reduce(0) { $0 + $1.totalNodeCount() }
    }

    public func totalProcessCount() -> Int {
        processes.count + children.reduce(0) { $0 + $1.totalProcessCount() }
    }

    public func allProcesses() -> [ProcessEntry] {
        processes + children.flatMap { $0.allProcesses() }
    }

    public func flattened(depth: Int = 0) -> [(node: CgroupNode, depth: Int)] {
        var result: [(CgroupNode, Int)] = [(self, depth)]
        for child in children {
            result.append(contentsOf: child.flattened(depth: depth + 1))
        }
        return result
    }
}

// MARK: - Sandbox Profile

public struct ResourceLimits: Codable, Equatable, Sendable {
    public var maxMemoryMB: Int
    public var maxCPUTimeSeconds: Int
    public var maxOpenFiles: Int
    public var maxProcesses: Int
    public var timeoutSeconds: Double

    public init(
        maxMemoryMB: Int = 256,
        maxCPUTimeSeconds: Int = 10,
        maxOpenFiles: Int = 128,
        maxProcesses: Int = 64,
        timeoutSeconds: Double = 10.0
    ) {
        self.maxMemoryMB = maxMemoryMB
        self.maxCPUTimeSeconds = maxCPUTimeSeconds
        self.maxOpenFiles = maxOpenFiles
        self.maxProcesses = maxProcesses
        self.timeoutSeconds = timeoutSeconds
    }
}

public struct SandboxProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: String { name }
    public var name: String
    public var description: String
    public var limits: ResourceLimits
    public var isolateEnv: Bool
    public var allowNetwork: Bool
    public var readOnlyFilesystem: Bool
    public var allowedEnvKeys: [String]
    public var customEnv: [String: String]
    public var workingDirectory: String
    public var enabledNamespaces: [NamespaceKind]
    public var useMacOSSandboxExec: Bool

    public init(
        name: String,
        description: String,
        limits: ResourceLimits = ResourceLimits(),
        isolateEnv: Bool = true,
        allowNetwork: Bool = false,
        readOnlyFilesystem: Bool = true,
        allowedEnvKeys: [String] = ["PATH", "LANG", "TERM"],
        customEnv: [String: String] = [:],
        workingDirectory: String = "",
        enabledNamespaces: [NamespaceKind] = [.pid, .mnt, .uts, .ipc, .cgroup],
        useMacOSSandboxExec: Bool = false
    ) {
        self.name = name
        self.description = description
        self.limits = limits
        self.isolateEnv = isolateEnv
        self.allowNetwork = allowNetwork
        self.readOnlyFilesystem = readOnlyFilesystem
        self.allowedEnvKeys = allowedEnvKeys
        self.customEnv = customEnv
        self.workingDirectory = workingDirectory
        self.enabledNamespaces = enabledNamespaces
        self.useMacOSSandboxExec = useMacOSSandboxExec
    }

    public func validate() throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            throw CageViewError.invalidProfile("Profile name cannot be empty.")
        }
        if limits.maxMemoryMB <= 0 {
            throw CageViewError.invalidProfile("maxMemoryMB must be greater than 0.")
        }
        if limits.maxCPUTimeSeconds <= 0 {
            throw CageViewError.invalidProfile("maxCPUTimeSeconds must be greater than 0.")
        }
        if limits.maxOpenFiles < 8 {
            throw CageViewError.invalidProfile("maxOpenFiles must be at least 8.")
        }
        if limits.maxProcesses <= 0 {
            throw CageViewError.invalidProfile("maxProcesses must be greater than 0.")
        }
        if limits.timeoutSeconds <= 0 {
            throw CageViewError.invalidProfile("timeoutSeconds must be greater than 0.")
        }
    }
}

public struct SandboxRunResult: Codable, Equatable, Sendable {
    public var profileName: String
    public var command: [String]
    public var exitCode: Int32
    public var timedOut: Bool
    public var durationMs: Double
    public var stdout: String
    public var stderr: String
    public var sandboxBackend: String
    public var timestamp: Date

    public init(
        profileName: String,
        command: [String],
        exitCode: Int32,
        timedOut: Bool,
        durationMs: Double,
        stdout: String,
        stderr: String,
        sandboxBackend: String,
        timestamp: Date = Date()
    ) {
        self.profileName = profileName
        self.command = command
        self.exitCode = exitCode
        self.timedOut = timedOut
        self.durationMs = durationMs
        self.stdout = stdout
        self.stderr = stderr
        self.sandboxBackend = sandboxBackend
        self.timestamp = timestamp
    }
}

public struct HistoryEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var profileName: String
    public var commandLine: String
    public var exitCode: Int32
    public var timedOut: Bool
    public var durationMs: Double
    public var timestamp: Date

    public init(
        id: String = UUID().uuidString,
        profileName: String,
        commandLine: String,
        exitCode: Int32,
        timedOut: Bool,
        durationMs: Double,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.profileName = profileName
        self.commandLine = commandLine
        self.exitCode = exitCode
        self.timedOut = timedOut
        self.durationMs = durationMs
        self.timestamp = timestamp
    }
}

// MARK: - Themes & Config

public struct AppTheme: Codable, Equatable, Sendable {
    public var name: String
    public var accentCode: Int      // ANSI 256 color
    public var secondaryCode: Int
    public var okCode: Int
    public var warnCode: Int
    public var dangerCode: Int
    public var mutedCode: Int
    public var headerCode: Int

    public init(
        name: String,
        accentCode: Int,
        secondaryCode: Int,
        okCode: Int,
        warnCode: Int,
        dangerCode: Int,
        mutedCode: Int,
        headerCode: Int
    ) {
        self.name = name
        self.accentCode = accentCode
        self.secondaryCode = secondaryCode
        self.okCode = okCode
        self.warnCode = warnCode
        self.dangerCode = dangerCode
        self.mutedCode = mutedCode
        self.headerCode = headerCode
    }

    public static let dark = AppTheme(
        name: "dark",
        accentCode: 39,
        secondaryCode: 141,
        okCode: 78,
        warnCode: 214,
        dangerCode: 203,
        mutedCode: 245,
        headerCode: 45
    )

    public static let nord = AppTheme(
        name: "nord",
        accentCode: 110,
        secondaryCode: 109,
        okCode: 108,
        warnCode: 179,
        dangerCode: 174,
        mutedCode: 60,
        headerCode: 116
    )

    public static let amber = AppTheme(
        name: "amber",
        accentCode: 214,
        secondaryCode: 172,
        okCode: 142,
        warnCode: 220,
        dangerCode: 167,
        mutedCode: 244,
        headerCode: 208
    )

    public static let matrix = AppTheme(
        name: "matrix",
        accentCode: 46,
        secondaryCode: 34,
        okCode: 82,
        warnCode: 190,
        dangerCode: 196,
        mutedCode: 242,
        headerCode: 40
    )

    public static let builtIns: [AppTheme] = [.dark, .nord, .amber, .matrix]
}

public struct AppConfig: Codable, Equatable, Sendable {
    public var activeThemeName: String
    public var activeProfileName: String
    public var preferDemoTopology: Bool
    public var maxHistoryEntries: Int

    public init(
        activeThemeName: String = "dark",
        activeProfileName: String = "strict",
        preferDemoTopology: Bool = false,
        maxHistoryEntries: Int = 50
    ) {
        self.activeThemeName = activeThemeName
        self.activeProfileName = activeProfileName
        self.preferDemoTopology = preferDemoTopology
        self.maxHistoryEntries = maxHistoryEntries
    }
}

public struct SystemSnapshot: Codable, Sendable {
    public var hostname: String
    public var osDescription: String
    public var architecture: String
    public var cpuCount: Int
    public var totalMemoryBytes: Int64
    public var sourceLabel: String
    public var rootCgroup: CgroupNode
    public var capturedAt: Date

    public init(
        hostname: String,
        osDescription: String,
        architecture: String,
        cpuCount: Int,
        totalMemoryBytes: Int64,
        sourceLabel: String,
        rootCgroup: CgroupNode,
        capturedAt: Date = Date()
    ) {
        self.hostname = hostname
        self.osDescription = osDescription
        self.architecture = architecture
        self.cpuCount = cpuCount
        self.totalMemoryBytes = totalMemoryBytes
        self.sourceLabel = sourceLabel
        self.rootCgroup = rootCgroup
        self.capturedAt = capturedAt
    }

    public func namespaceGroups() -> [NamespaceKind: [String: [ProcessEntry]]] {
        var result: [NamespaceKind: [String: [ProcessEntry]]] = [:]
        for proc in rootCgroup.allProcesses() {
            for ns in proc.namespaces {
                result[ns.kind, default: [:]][ns.label, default: []].append(proc)
            }
        }
        return result
    }
}
