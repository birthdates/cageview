import Foundation

public struct UndoStack<Value: Equatable> {
    public private(set) var current: Value
    private var undoHistory: [Value] = []
    private var redoHistory: [Value] = []
    public let maxDepth: Int

    public init(initial: Value, maxDepth: Int = 50) {
        self.current = initial
        self.maxDepth = maxDepth
    }

    public var canUndo: Bool { !undoHistory.isEmpty }
    public var canRedo: Bool { !redoHistory.isEmpty }
    public var undoCount: Int { undoHistory.count }
    public var redoCount: Int { redoHistory.count }

    public mutating func push(_ newValue: Value) {
        guard newValue != current else { return }
        undoHistory.append(current)
        if undoHistory.count > maxDepth {
            undoHistory.removeFirst()
        }
        current = newValue
        redoHistory.removeAll()
    }

    @discardableResult
    public mutating func undo() -> Value? {
        guard let prev = undoHistory.popLast() else { return nil }
        redoHistory.append(current)
        current = prev
        return current
    }

    @discardableResult
    public mutating func redo() -> Value? {
        guard let next = redoHistory.popLast() else { return nil }
        undoHistory.append(current)
        current = next
        return current
    }
}

public enum ProfileLibrary {
    public static let strict = SandboxProfile(
        name: "strict",
        description: "Minimal air-gapped sandbox with tight memory, CPU, and FD caps.",
        limits: ResourceLimits(maxMemoryMB: 128, maxCPUTimeSeconds: 5, maxOpenFiles: 64, maxProcesses: 16, timeoutSeconds: 5.0),
        isolateEnv: true,
        allowNetwork: false,
        readOnlyFilesystem: true,
        allowedEnvKeys: ["PATH", "LANG"],
        enabledNamespaces: [.pid, .net, .mnt, .ipc, .uts, .user, .cgroup],
        useMacOSSandboxExec: false
    )

    public static let worker = SandboxProfile(
        name: "worker",
        description: "Balanced profile for background batch jobs and build tasks.",
        limits: ResourceLimits(maxMemoryMB: 1024, maxCPUTimeSeconds: 30, maxOpenFiles: 512, maxProcesses: 128, timeoutSeconds: 30.0),
        isolateEnv: true,
        allowNetwork: false,
        readOnlyFilesystem: false,
        allowedEnvKeys: ["PATH", "HOME", "LANG", "TMPDIR"],
        enabledNamespaces: [.pid, .mnt, .uts, .cgroup],
        useMacOSSandboxExec: false
    )

    public static let networkIsolated = SandboxProfile(
        name: "net-isolated",
        description: "Read-only filesystem with network explicitly denied via sandbox policy.",
        limits: ResourceLimits(maxMemoryMB: 256, maxCPUTimeSeconds: 10, maxOpenFiles: 128, maxProcesses: 32, timeoutSeconds: 10.0),
        isolateEnv: true,
        allowNetwork: false,
        readOnlyFilesystem: true,
        allowedEnvKeys: ["PATH", "LANG", "TERM"],
        enabledNamespaces: [.net, .pid, .mnt, .uts, .cgroup],
        useMacOSSandboxExec: true
    )

    public static let devShell = SandboxProfile(
        name: "dev-shell",
        description: "Relaxed local runner with inherited network for quick testing.",
        limits: ResourceLimits(maxMemoryMB: 2048, maxCPUTimeSeconds: 60, maxOpenFiles: 1024, maxProcesses: 256, timeoutSeconds: 60.0),
        isolateEnv: false,
        allowNetwork: true,
        readOnlyFilesystem: false,
        allowedEnvKeys: ["PATH", "HOME", "LANG", "TERM", "USER"],
        enabledNamespaces: [.uts, .cgroup],
        useMacOSSandboxExec: false
    )

    public static let builtIns: [SandboxProfile] = [strict, worker, networkIsolated, devShell]

    public static func all(including custom: [SandboxProfile] = []) -> [SandboxProfile] {
        var list = builtIns
        for profile in custom where !list.contains(where: { $0.name == profile.name }) {
            list.append(profile)
        }
        return list
    }
}
