import Foundation

public struct SystemInspector {
    public init() {}

    /// Captures a live host snapshot on Linux (`/proc` + `/sys/fs/cgroup`) or macOS (`ps` + ProcessInfo),
    /// or returns the rich preloaded demo topology when `preferDemo` is true.
    public func captureSnapshot(preferDemo: Bool = false) -> SystemSnapshot {
        let info = ProcessInfo.processInfo
        let host = info.hostName
        let os = info.operatingSystemVersionString
        let cpus = info.activeProcessorCount
        let totalMem = Int64(info.physicalMemory)

        #if arch(arm64)
        let arch = "arm64"
        #elseif arch(x86_64)
        let arch = "x86_64"
        #else
        let arch = "unknown"
        #endif

        if preferDemo {
            return SystemSnapshot(
                hostname: "node-prod-01.cageview.local",
                osDescription: "Linux 6.8.0-cgroupv2 (demo topology)",
                architecture: arch,
                cpuCount: max(cpus, 8),
                totalMemoryBytes: max(totalMem, 32 * 1024 * 1024 * 1024),
                sourceLabel: "demo-topology",
                rootCgroup: Self.buildDemoTopology()
            )
        }

        #if os(Linux)
        if let root = try? readLinuxCgroupRoot() {
            return SystemSnapshot(
                hostname: host,
                osDescription: os,
                architecture: arch,
                cpuCount: cpus,
                totalMemoryBytes: totalMem,
                sourceLabel: "linux-cgroupv2",
                rootCgroup: root
            )
        }
        #endif

        // macOS (or Linux fallback): inspect real running host processes and organize into logical slices
        let procs = readHostProcesses(limit: 40)
        let root = buildMacOSLogicalCgroups(from: procs, totalMemoryBytes: totalMem)
        return SystemSnapshot(
            hostname: host,
            osDescription: os,
            architecture: arch,
            cpuCount: cpus,
            totalMemoryBytes: totalMem,
            sourceLabel: "host-live (\(procs.count) procs)",
            rootCgroup: root
        )
    }

    // MARK: - Live Process Inspection (macOS & Linux fallback)

    public func readHostProcesses(limit: Int = 40) -> [ProcessEntry] {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-axo", "pid=,ppid=,user=,%cpu=,rss=,state=,comm="]

        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()

        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard let text = String(data: data, encoding: .utf8) else { return [] }
            return Self.parsePSOutput(text, limit: limit)
        } catch {
            return []
        }
    }

    public static func parsePSOutput(_ output: String, limit: Int = 40) -> [ProcessEntry] {
        var entries: [ProcessEntry] = []
        let lines = output.split(separator: "\n")
        for line in lines {
            let parts = line.split(maxSplits: 6, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            guard parts.count >= 7,
                  let pid = Int(parts[0]),
                  let ppid = Int(parts[1]) else { continue }
            let user = String(parts[2])
            let cpu = Double(parts[3]) ?? 0.0
            let rssKB = Int64(parts[4]) ?? 0
            let state = String(parts[5])
            let cmd = String(parts[6])
            let group = classifyCommand(cmd, user: user)
            let ns = syntheticNamespaces(for: group, pid: pid)
            entries.append(ProcessEntry(
                pid: pid,
                ppid: ppid,
                user: user,
                command: cmd,
                cpuPercent: cpu,
                memoryBytes: rssKB * 1024,
                cgroupPath: group,
                namespaces: ns,
                state: state
            ))
        }
        entries.sort { ($0.memoryBytes, $0.cpuPercent) > ($1.memoryBytes, $1.cpuPercent) }
        return Array(entries.prefix(limit))
    }

    private static func classifyCommand(_ cmd: String, user: String) -> String {
        let lower = cmd.lowercased()
        if user == "root" || lower.contains("launchd") || lower.contains("kernel") {
            return "/system.slice"
        }
        if lower.contains("swift") || lower.contains("clang") || lower.contains("node") || lower.contains("python") || lower.contains("git") {
            return "/sandbox.slice/dev-tools.scope"
        }
        if lower.contains("chrome") || lower.contains("safari") || lower.contains("firefox") || lower.contains("code") {
            return "/user.slice/apps.scope"
        }
        return "/user.slice/session.scope"
    }

    private static func syntheticNamespaces(for cgroupPath: String, pid: Int) -> [NamespaceInfo] {
        let bucket = cgroupPath.contains("sandbox") ? "204" : (cgroupPath.contains("system") ? "001" : "102")
        return [
            NamespaceInfo(kind: .pid, id: "4026531\(bucket)"),
            NamespaceInfo(kind: .net, id: cgroupPath.contains("sandbox") ? "4026532204" : "4026531992"),
            NamespaceInfo(kind: .mnt, id: "402653184\(bucket.suffix(1))"),
            NamespaceInfo(kind: .uts, id: "4026531838"),
            NamespaceInfo(kind: .user, id: cgroupPath.contains("system") ? "4026531837" : "4026532100"),
            NamespaceInfo(kind: .cgroup, id: "4026531\(bucket)"),
        ]
    }

    private func buildMacOSLogicalCgroups(from processes: [ProcessEntry], totalMemoryBytes: Int64) -> CgroupNode {
        var byPath: [String: [ProcessEntry]] = [:]
        for p in processes {
            byPath[p.cgroupPath, default: []].append(p)
        }

        func makeLeaf(name: String, path: String, cpuQuota: Double?, memLimit: Int64?, pidsMax: Int?) -> CgroupNode {
            let procs = byPath[path] ?? []
            let usage = CgroupUsage(
                cpuPercent: procs.reduce(0) { $0 + $1.cpuPercent },
                memoryBytes: procs.reduce(0) { $0 + $1.memoryBytes },
                pidsCurrent: procs.count
            )
            return CgroupNode(
                name: name,
                path: path,
                version: 2,
                controllers: ["cpu", "memory", "pids"],
                limits: CgroupLimits(cpuQuotaPercent: cpuQuota, memoryMaxBytes: memLimit, pidsMax: pidsMax),
                usage: usage,
                processes: procs,
                children: [],
                isSynthetic: true
            )
        }

        let systemSlice = makeLeaf(
            name: "system.slice",
            path: "/system.slice",
            cpuQuota: 400,
            memLimit: totalMemoryBytes / 2,
            pidsMax: 2048
        )
        let appsScope = makeLeaf(
            name: "apps.scope",
            path: "/user.slice/apps.scope",
            cpuQuota: 300,
            memLimit: totalMemoryBytes / 2,
            pidsMax: 1024
        )
        let sessionScope = makeLeaf(
            name: "session.scope",
            path: "/user.slice/session.scope",
            cpuQuota: 200,
            memLimit: totalMemoryBytes / 3,
            pidsMax: 512
        )
        let userSlice = CgroupNode(
            name: "user.slice",
            path: "/user.slice",
            version: 2,
            controllers: ["cpu", "memory", "pids"],
            limits: CgroupLimits(cpuQuotaPercent: 600, memoryMaxBytes: totalMemoryBytes, pidsMax: 2048),
            usage: CgroupUsage(
                cpuPercent: appsScope.usage.cpuPercent + sessionScope.usage.cpuPercent,
                memoryBytes: appsScope.usage.memoryBytes + sessionScope.usage.memoryBytes,
                pidsCurrent: appsScope.usage.pidsCurrent + sessionScope.usage.pidsCurrent
            ),
            processes: [],
            children: [appsScope, sessionScope],
            isSynthetic: true
        )
        let devScope = makeLeaf(
            name: "dev-tools.scope",
            path: "/sandbox.slice/dev-tools.scope",
            cpuQuota: 200,
            memLimit: 4 * 1024 * 1024 * 1024,
            pidsMax: 256
        )
        let sandboxSlice = CgroupNode(
            name: "sandbox.slice",
            path: "/sandbox.slice",
            version: 2,
            controllers: ["cpu", "memory", "io", "pids"],
            limits: CgroupLimits(cpuQuotaPercent: 200, memoryMaxBytes: 4 * 1024 * 1024 * 1024, pidsMax: 256),
            usage: devScope.usage,
            processes: [],
            children: [devScope],
            isSynthetic: true
        )

        let totalCPU = systemSlice.usage.cpuPercent + userSlice.usage.cpuPercent + sandboxSlice.usage.cpuPercent
        let totalMem = systemSlice.usage.memoryBytes + userSlice.usage.memoryBytes + sandboxSlice.usage.memoryBytes
        let totalPids = systemSlice.usage.pidsCurrent + userSlice.usage.pidsCurrent + sandboxSlice.usage.pidsCurrent

        return CgroupNode(
            name: "root (/)",
            path: "/",
            version: 2,
            controllers: ["cpu", "memory", "io", "pids"],
            limits: CgroupLimits(cpuQuotaPercent: nil, memoryMaxBytes: totalMemoryBytes, pidsMax: 4096),
            usage: CgroupUsage(cpuPercent: totalCPU, memoryBytes: totalMem, pidsCurrent: totalPids),
            processes: [],
            children: [systemSlice, userSlice, sandboxSlice],
            isSynthetic: true
        )
    }

    // MARK: - Linux cgroup v2 Reader

    #if os(Linux)
    private func readLinuxCgroupRoot() throws -> CgroupNode {
        let rootURL = URL(fileURLWithPath: "/sys/fs/cgroup")
        guard FileManager.default.fileExists(atPath: rootURL.path) else {
            throw CageViewError.ioError("/sys/fs/cgroup not found")
        }
        return readLinuxCgroupNode(url: rootURL, path: "/", maxDepth: 2)
    }

    private func readLinuxCgroupNode(url: URL, path: String, maxDepth: Int) -> CgroupNode {
        let fm = FileManager.default
        let controllersStr = (try? String(contentsOf: url.appendingPathComponent("cgroup.controllers"), encoding: .utf8)) ?? ""
        let controllers = controllersStr.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let pidsCurrent = Int(((try? String(contentsOf: url.appendingPathComponent("pids.current"), encoding: .utf8)) ?? "0").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let memCurrent = Int64(((try? String(contentsOf: url.appendingPathComponent("memory.current"), encoding: .utf8)) ?? "0").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let memMaxRaw = ((try? String(contentsOf: url.appendingPathComponent("memory.max"), encoding: .utf8)) ?? "max").trimmingCharacters(in: .whitespacesAndNewlines)
        let memMax = memMaxRaw == "max" ? nil : Int64(memMaxRaw)

        var children: [CgroupNode] = []
        if maxDepth > 0, let contents = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey]) {
            for child in contents.prefix(8) {
                if (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    let childPath = path == "/" ? "/\(child.lastPathComponent)" : "\(path)/\(child.lastPathComponent)"
                    children.append(readLinuxCgroupNode(url: child, path: childPath, maxDepth: maxDepth - 1))
                }
            }
        }

        return CgroupNode(
            name: path == "/" ? "root (/)" : url.lastPathComponent,
            path: path,
            version: 2,
            controllers: controllers.isEmpty ? ["pids", "memory"] : controllers,
            limits: CgroupLimits(memoryMaxBytes: memMax),
            usage: CgroupUsage(memoryBytes: memCurrent, pidsCurrent: pidsCurrent),
            processes: [],
            children: children,
            isSynthetic: false
        )
    }
    #endif

    // MARK: - Rich Preloaded Demo Topology

    public static func buildDemoTopology() -> CgroupNode {
        let mb: Int64 = 1024 * 1024
        let gb: Int64 = 1024 * mb

        func ns(_ pid: String, _ net: String, _ mnt: String, _ user: String, _ uts: String = "4026531838") -> [NamespaceInfo] {
            [
                NamespaceInfo(kind: .pid, id: pid),
                NamespaceInfo(kind: .net, id: net),
                NamespaceInfo(kind: .mnt, id: mnt),
                NamespaceInfo(kind: .user, id: user),
                NamespaceInfo(kind: .uts, id: uts),
                NamespaceInfo(kind: .cgroup, id: pid),
            ]
        }

        let apiProcs = [
            ProcessEntry(pid: 14201, ppid: 14190, user: "app", command: "api-gateway --port 8443", cpuPercent: 64.2, memoryBytes: 412 * mb, cgroupPath: "/kubepods.slice/api-gw.scope", namespaces: ns("4026532401", "4026532402", "4026532403", "4026532404", "4026532405")),
            ProcessEntry(pid: 14218, ppid: 14201, user: "app", command: "envoy-sidecar -c /etc/envoy.yaml", cpuPercent: 18.7, memoryBytes: 148 * mb, cgroupPath: "/kubepods.slice/api-gw.scope", namespaces: ns("4026532401", "4026532402", "4026532403", "4026532404", "4026532405")),
        ]
        let workerProcs = [
            ProcessEntry(pid: 18902, ppid: 18890, user: "worker", command: "media-transcoder --jobs 4", cpuPercent: 182.5, memoryBytes: 1620 * mb, cgroupPath: "/kubepods.slice/worker-pool.scope", namespaces: ns("4026532501", "4026532502", "4026532503", "4026532504", "4026532505")),
            ProcessEntry(pid: 18944, ppid: 18902, user: "worker", command: "ffmpeg -i pipe:0 -f webm", cpuPercent: 95.1, memoryBytes: 640 * mb, cgroupPath: "/kubepods.slice/worker-pool.scope", namespaces: ns("4026532501", "4026532502", "4026532503", "4026532504", "4026532505")),
        ]
        let sandboxProcs = [
            ProcessEntry(pid: 22104, ppid: 22100, user: "nobody", command: "untrusted-eval --seccomp strict", cpuPercent: 11.4, memoryBytes: 42 * mb, cgroupPath: "/cageview.slice/strict-eval.scope", namespaces: ns("4026532901", "4026532902", "4026532903", "4026532904", "4026532905")),
        ]
        let sysProcs = [
            ProcessEntry(pid: 1, ppid: 0, user: "root", command: "/sbin/init systemd", cpuPercent: 1.2, memoryBytes: 18 * mb, cgroupPath: "/system.slice", namespaces: ns("4026531836", "4026531992", "4026531840", "4026531837")),
            ProcessEntry(pid: 412, ppid: 1, user: "root", command: "containerd --config /etc/containerd.toml", cpuPercent: 6.8, memoryBytes: 112 * mb, cgroupPath: "/system.slice", namespaces: ns("4026531836", "4026531992", "4026531840", "4026531837")),
        ]

        let apiNode = CgroupNode(
            name: "api-gw.scope",
            path: "/kubepods.slice/api-gw.scope",
            limits: CgroupLimits(cpuQuotaPercent: 200, memoryMaxBytes: 1 * gb, pidsMax: 128, ioWeight: 500),
            usage: CgroupUsage(cpuPercent: 82.9, memoryBytes: 560 * mb, pidsCurrent: 2, ioReadBytesPerSec: 12 * mb, ioWriteBytesPerSec: 4 * mb),
            processes: apiProcs,
            isSynthetic: true
        )
        let workerNode = CgroupNode(
            name: "worker-pool.scope",
            path: "/kubepods.slice/worker-pool.scope",
            limits: CgroupLimits(cpuQuotaPercent: 400, memoryMaxBytes: 4 * gb, pidsMax: 256, ioWeight: 300),
            usage: CgroupUsage(cpuPercent: 277.6, memoryBytes: 2260 * mb, pidsCurrent: 2, ioReadBytesPerSec: 84 * mb, ioWriteBytesPerSec: 46 * mb),
            processes: workerProcs,
            isSynthetic: true
        )
        let kubeSlice = CgroupNode(
            name: "kubepods.slice",
            path: "/kubepods.slice",
            limits: CgroupLimits(cpuQuotaPercent: 600, memoryMaxBytes: 16 * gb, pidsMax: 2048, ioWeight: 400),
            usage: CgroupUsage(cpuPercent: 360.5, memoryBytes: 2820 * mb, pidsCurrent: 4, ioReadBytesPerSec: 96 * mb, ioWriteBytesPerSec: 50 * mb),
            children: [apiNode, workerNode],
            isSynthetic: true
        )
        let strictNode = CgroupNode(
            name: "strict-eval.scope",
            path: "/cageview.slice/strict-eval.scope",
            limits: CgroupLimits(cpuQuotaPercent: 50, memoryMaxBytes: 128 * mb, pidsMax: 16, ioWeight: 100),
            usage: CgroupUsage(cpuPercent: 11.4, memoryBytes: 42 * mb, pidsCurrent: 1, ioReadBytesPerSec: 256 * 1024, ioWriteBytesPerSec: 0),
            processes: sandboxProcs,
            isSynthetic: true
        )
        let cageSlice = CgroupNode(
            name: "cageview.slice",
            path: "/cageview.slice",
            limits: CgroupLimits(cpuQuotaPercent: 200, memoryMaxBytes: 2 * gb, pidsMax: 128, ioWeight: 150),
            usage: strictNode.usage,
            children: [strictNode],
            isSynthetic: true
        )
        let sysSlice = CgroupNode(
            name: "system.slice",
            path: "/system.slice",
            limits: CgroupLimits(cpuQuotaPercent: 200, memoryMaxBytes: 4 * gb, pidsMax: 1024, ioWeight: 800),
            usage: CgroupUsage(cpuPercent: 8.0, memoryBytes: 130 * mb, pidsCurrent: 2, ioReadBytesPerSec: 4 * mb, ioWriteBytesPerSec: 2 * mb),
            processes: sysProcs,
            isSynthetic: true
        )

        return CgroupNode(
            name: "root (/)",
            path: "/",
            limits: CgroupLimits(cpuQuotaPercent: nil, memoryMaxBytes: 32 * gb, pidsMax: 32768, ioWeight: 1000),
            usage: CgroupUsage(cpuPercent: 379.9, memoryBytes: 2992 * mb, pidsCurrent: 7, ioReadBytesPerSec: 100 * mb, ioWriteBytesPerSec: 52 * mb),
            children: [sysSlice, kubeSlice, cageSlice],
            isSynthetic: true
        )
    }
}
