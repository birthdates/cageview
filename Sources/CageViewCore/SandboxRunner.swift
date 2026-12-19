import Foundation

public struct SandboxRunner {
    public init() {}

    /// Generates a real macOS sandbox-exec SBPL profile string for a given SandboxProfile.
    public static func generateSBPLProfile(for profile: SandboxProfile) -> String {
        var rules = [
            "(version 1)",
            "(allow default)",
        ]
        if !profile.allowNetwork {
            rules.append("(deny network*)")
        }
        if profile.readOnlyFilesystem {
            rules.append("(deny file-write* (subpath \"/\"))")
            rules.append("(allow file-write* (subpath \"/tmp\") (subpath \"/dev\"))")
        }
        return rules.joined(separator: "\n")
    }

    /// Generates a POSIX shell wrapper that enforces rlimit constraints before exec'ing the target command.
    public static func buildRlimitPrefix(for profile: SandboxProfile) -> String {
        var parts: [String] = []
        parts.append("ulimit -t \(max(1, profile.limits.maxCPUTimeSeconds)) 2>/dev/null || true")
        parts.append("ulimit -n \(max(8, profile.limits.maxOpenFiles)) 2>/dev/null || true")
        #if os(Linux)
        let memKB = max(16384, profile.limits.maxMemoryMB * 1024)
        parts.append("ulimit -v \(memKB) 2>/dev/null || true")
        parts.append("ulimit -u \(max(1, profile.limits.maxProcesses)) 2>/dev/null || true")
        #endif
        return parts.joined(separator: "; ")
    }

    /// Runs a command inside the configured sandbox profile with real env isolation, rlimits, and timeout enforcement.
    public func run(command: [String], profile: SandboxProfile) throws -> SandboxRunResult {
        try profile.validate()
        guard let executable = command.first, !executable.isEmpty else {
            throw CageViewError.invalidArgument("No command specified to run inside the sandbox.")
        }

        let start = Date()
        let process = Process()

        let useSandboxExec = profile.useMacOSSandboxExec && FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec")
        let prefix = Self.buildRlimitPrefix(for: profile)
        let script = "\(prefix); exec \"$@\""

        if useSandboxExec {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
            let sbpl = Self.generateSBPLProfile(for: profile)
            process.arguments = ["-p", sbpl, "/bin/sh", "-c", script, "cageview-sandbox"] + command
        } else {
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", script, "cageview-sandbox"] + command
        }

        // Environment isolation
        if profile.isolateEnv {
            var env: [String: String] = [:]
            let parent = ProcessInfo.processInfo.environment
            for key in profile.allowedEnvKeys {
                if let val = parent[key] {
                    env[key] = val
                }
            }
            for (k, v) in profile.customEnv {
                env[k] = v
            }
            env["CAGEVIEW_SANDBOX"] = profile.name
            process.environment = env
        } else if !profile.customEnv.isEmpty {
            var env = ProcessInfo.processInfo.environment
            for (k, v) in profile.customEnv {
                env[k] = v
            }
            process.environment = env
        }

        if !profile.workingDirectory.isEmpty {
            process.currentDirectoryURL = URL(fileURLWithPath: profile.workingDirectory)
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            throw CageViewError.commandNotFound(executable)
        }

        let semaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            semaphore.signal()
        }

        let timeout = profile.limits.timeoutSeconds
        let waitResult = semaphore.wait(timeout: .now() + timeout)
        var timedOut = false

        if waitResult == .timedOut {
            timedOut = true
            process.terminate()
            _ = semaphore.wait(timeout: .now() + 0.5)
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }

        let durationMs = Date().timeIntervalSince(start) * 1000.0
        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()

        let backend = useSandboxExec ? "macos-sandbox-exec+rlimit" : "posix-rlimit+env"
        return SandboxRunResult(
            profileName: profile.name,
            command: command,
            exitCode: timedOut ? 124 : process.terminationStatus,
            timedOut: timedOut,
            durationMs: durationMs,
            stdout: String(data: stdoutData, encoding: .utf8) ?? "",
            stderr: String(data: stderrData, encoding: .utf8) ?? "",
            sandboxBackend: backend
        )
    }
}
