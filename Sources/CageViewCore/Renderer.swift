import Foundation

public struct Renderer {
    public var theme: AppTheme
    public var useColor: Bool

    public init(theme: AppTheme = .dark, useColor: Bool = true) {
        self.theme = theme
        self.useColor = useColor
    }

    private func fg(_ code: Int, _ text: String, bold: Bool = false) -> String {
        guard useColor else { return text }
        let b = bold ? "1;" : ""
        return "\u{001B}[\(b)38;5;\(code)m\(text)\u{001B}[0m"
    }

    public func bar(ratio: Double, width: Int = 18) -> String {
        let clamped = max(0.0, min(1.0, ratio))
        let filled = Int((clamped * Double(width)).rounded())
        let empty = max(0, width - filled)
        let color = clamped >= 0.85 ? theme.dangerCode : (clamped >= 0.60 ? theme.warnCode : theme.okCode)
        return fg(color, String(repeating: "█", count: filled)) + fg(theme.mutedCode, String(repeating: "░", count: empty))
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var idx = 0
        while value >= 1024 && idx < units.count - 1 {
            value /= 1024
            idx += 1
        }
        if idx == 0 { return "\(bytes) B" }
        return String(format: "%.1f %@", value, units[idx])
    }

    public func renderHeader(title: String, subtitle: String, width: Int = 78) -> String {
        let inner = width - 2
        let top = fg(theme.headerCode, "╭" + String(repeating: "─", count: inner) + "╮")
        let titleLine = " \(title)  " + fg(theme.mutedCode, subtitle)
        let mid = fg(theme.headerCode, "│") + padVisible(titleLine, to: inner) + fg(theme.headerCode, "│")
        let bot = fg(theme.headerCode, "╰" + String(repeating: "─", count: inner) + "╯")
        return [top, mid, bot].joined(separator: "\n")
    }

    public func renderSnapshot(
        _ snapshot: SystemSnapshot,
        filter: String = "",
        selectedIndex: Int? = nil,
        activeTab: String = "cgroups"
    ) -> String {
        var lines: [String] = []
        let sub = "\(snapshot.hostname) • \(snapshot.sourceLabel) • \(snapshot.cpuCount) CPU • \(Self.formatBytes(snapshot.totalMemoryBytes))"
        lines.append(renderHeader(title: fg(theme.accentCode, "CAGEVIEW", bold: true), subtitle: sub))

        let tabs = ["cgroups", "namespaces", "profiles", "history"].map { tab in
            if tab == activeTab {
                return fg(theme.accentCode, "[\(tab.uppercased())]", bold: true)
            }
            return fg(theme.mutedCode, " \(tab.uppercased()) ")
        }.joined(separator: "  ")
        lines.append("  " + tabs + (filter.isEmpty ? "" : "   " + fg(theme.warnCode, "filter: \"\(filter)\"")))
        lines.append("")

        switch activeTab {
        case "namespaces":
            lines.append(contentsOf: renderNamespaces(snapshot, filter: filter))
        default:
            lines.append(contentsOf: renderCgroupTree(snapshot.rootCgroup, filter: filter, selectedIndex: selectedIndex))
        }
        return lines.joined(separator: "\n")
    }

    public func renderCgroupTree(_ root: CgroupNode, filter: String = "", selectedIndex: Int? = nil) -> [String] {
        var lines: [String] = []
        let header = "  " + padRight("CGROUP", 32) + " " + padRight("MEMORY", 18) + " " + padRight("CPU", 10) + " " + padRight("PIDS", 10) + " CONTROLLERS"
        lines.append(fg(theme.mutedCode, header, bold: true))
        lines.append(fg(theme.mutedCode, "  " + String(repeating: "─", count: 78)))

        let nodes = root.flattened()
        let lowerFilter = filter.lowercased()
        for (idx, item) in nodes.enumerated() {
            let node = item.node
            if !lowerFilter.isEmpty {
                let matchesNode = node.path.lowercased().contains(lowerFilter) || node.name.lowercased().contains(lowerFilter)
                let matchesProc = node.processes.contains { $0.command.lowercased().contains(lowerFilter) }
                if !matchesNode && !matchesProc { continue }
            }

            let indent = String(repeating: "  ", count: item.depth)
            let branch = item.depth == 0 ? "◆ " : "├─ "
            let pointer = (selectedIndex == idx) ? fg(theme.accentCode, "› ", bold: true) : "  "
            let labelRaw = indent + branch + node.name
            let memRatio: Double = {
                if let maxMem = node.limits.memoryMaxBytes, maxMem > 0 {
                    return Double(node.usage.memoryBytes) / Double(maxMem)
                }
                return 0.0
            }()
            let memText = Self.formatBytes(node.usage.memoryBytes)
            let cpuText = String(format: "%.1f%%", node.usage.cpuPercent)
            let pidText = node.limits.pidsMax.map { "\(node.usage.pidsCurrent)/\($0)" } ?? "\(node.usage.pidsCurrent)"
            let ctrlText = node.controllers.joined(separator: ",")

            let row = "\(pointer)\(padVisible(fg(selectedIndex == idx ? theme.accentCode : theme.secondaryCode, labelRaw, bold: selectedIndex == idx), to: 32)) \(bar(ratio: memRatio, width: 8)) \(memText.padding(toLength: 9, withPad: " ", startingAt: 0)) \(cpuText.padding(toLength: 10, withPad: " ", startingAt: 0)) \(pidText.padding(toLength: 10, withPad: " ", startingAt: 0)) \(fg(theme.mutedCode, ctrlText))"
            lines.append(row)

            if selectedIndex == idx || nodes.count <= 8 {
                for proc in node.processes.prefix(3) {
                    let pIndent = indent + "   "
                    let pLine = "    \(pIndent)\(fg(theme.mutedCode, "↳")) pid \(fg(theme.okCode, String(proc.pid)))  \(proc.command)  \(fg(theme.mutedCode, "(\(Self.formatBytes(proc.memoryBytes)), \(String(format: "%.1f%%", proc.cpuPercent)) cpu)"))"
                    lines.append(pLine)
                }
            }
        }
        return lines
    }

    public func renderNamespaces(_ snapshot: SystemSnapshot, filter: String = "") -> [String] {
        var lines: [String] = []
        let groups = snapshot.namespaceGroups()
        let lowerFilter = filter.lowercased()
        for kind in NamespaceKind.allCases {
            guard let map = groups[kind], !map.isEmpty else { continue }
            lines.append("  " + fg(theme.accentCode, "\(kind.displayName)", bold: true) + "  " + fg(theme.mutedCode, kind.summary))
            for (label, procs) in map.sorted(by: { $0.key < $1.key }).prefix(4) {
                if !lowerFilter.isEmpty && !label.lowercased().contains(lowerFilter) && !procs.contains(where: { $0.command.lowercased().contains(lowerFilter) }) {
                    continue
                }
                let sample = procs.prefix(2).map { "\($0.pid):\($0.command.split(separator: " ").first ?? "")" }.joined(separator: ", ")
                lines.append("    \(fg(theme.secondaryCode, "├─")) \(label)  \(fg(theme.mutedCode, "(\(procs.count) proc: \(sample))"))")
            }
            lines.append("")
        }
        if lines.isEmpty {
            lines.append("  " + fg(theme.mutedCode, "No namespaces matched filter."))
        }
        return lines
    }

    public func renderProfiles(_ profiles: [SandboxProfile], activeName: String, undoCount: Int = 0, redoCount: Int = 0) -> String {
        var lines: [String] = []
        lines.append("  " + fg(theme.accentCode, "SANDBOX PROFILES", bold: true) + "  " + fg(theme.mutedCode, "(undo: \(undoCount), redo: \(redoCount))"))
        lines.append(fg(theme.mutedCode, "  " + String(repeating: "─", count: 78)))
        for p in profiles {
            let marker = p.name == activeName ? fg(theme.okCode, "● ", bold: true) : "  "
            let flags = [
                p.isolateEnv ? "env-iso" : "env-host",
                p.allowNetwork ? "net-on" : "net-off",
                p.readOnlyFilesystem ? "ro-fs" : "rw-fs",
            ].joined(separator: " ")
            lines.append("  \(marker)\(fg(theme.secondaryCode, p.name.padding(toLength: 16, withPad: " ", startingAt: 0), bold: p.name == activeName)) mem=\(p.limits.maxMemoryMB)MB cpu=\(p.limits.maxCPUTimeSeconds)s timeout=\(Int(p.limits.timeoutSeconds))s  \(fg(theme.mutedCode, "[\(flags)]"))")
            lines.append("      \(fg(theme.mutedCode, p.description))")
        }
        return lines.joined(separator: "\n")
    }

    public func renderHistory(_ entries: [HistoryEntry]) -> String {
        var lines: [String] = []
        lines.append("  " + fg(theme.accentCode, "RECENT SANDBOX RUNS", bold: true))
        lines.append(fg(theme.mutedCode, "  " + String(repeating: "─", count: 78)))
        if entries.isEmpty {
            lines.append("  " + fg(theme.mutedCode, "No runs recorded yet. Try: cageview run --profile strict -- /bin/echo hello"))
            return lines.joined(separator: "\n")
        }
        for e in entries.prefix(15) {
            let status = e.timedOut ? fg(theme.warnCode, "TIMEOUT") : (e.exitCode == 0 ? fg(theme.okCode, "EXIT 0 ") : fg(theme.dangerCode, "EXIT \(e.exitCode)"))
            let dur = String(format: "%6.1fms", e.durationMs)
            lines.append("  \(status)  \(fg(theme.mutedCode, dur))  [\(fg(theme.secondaryCode, e.profileName))]  \(e.commandLine)")
        }
        return lines.joined(separator: "\n")
    }

    public func renderRunResult(_ result: SandboxRunResult) -> String {
        var lines: [String] = []
        let status = result.timedOut ? fg(theme.warnCode, "TIMEOUT", bold: true) : (result.exitCode == 0 ? fg(theme.okCode, "OK (exit 0)", bold: true) : fg(theme.dangerCode, "EXIT \(result.exitCode)", bold: true))
        lines.append(renderHeader(title: "SANDBOX RUN • \(result.profileName)", subtitle: "\(result.sandboxBackend) • \(String(format: "%.1fms", result.durationMs))"))
        lines.append("  Status : \(status)")
        lines.append("  Command: \(result.command.joined(separator: " "))")
        if !result.stdout.isEmpty {
            lines.append("  " + fg(theme.mutedCode, "── stdout ──"))
            for l in result.stdout.split(separator: "\n", omittingEmptySubsequences: false) {
                lines.append("  \(l)")
            }
        }
        if !result.stderr.isEmpty {
            lines.append("  " + fg(theme.dangerCode, "── stderr ──"))
            for l in result.stderr.split(separator: "\n", omittingEmptySubsequences: false) {
                lines.append("  \(l)")
            }
        }
        return lines.joined(separator: "\n")
    }

    public func renderBenchmarks(_ results: [BenchmarkResult]) -> String {
        var lines: [String] = []
        lines.append(renderHeader(title: fg(theme.accentCode, "CAGEVIEW BENCHMARKS", bold: true), subtitle: "zero-dependency Swift core"))
        lines.append("")
        let benchHeader = "  " + padRight("BENCHMARK", 24) + " " + padLeft("ITERS", 10) + " " + padLeft("TOTAL (ms)", 12) + " " + padLeft("AVG (ms)", 12) + " " + padLeft("OPS/SEC", 14)
        lines.append(fg(theme.mutedCode, benchHeader, bold: true))
        lines.append(fg(theme.mutedCode, "  " + String(repeating: "─", count: 76)))
        for r in results {
            lines.append("  " + padRight(r.name, 24) + " " + String(format: "%10d %12.2f %12.4f %14.0f", r.iterations, r.totalMs, r.avgMs, r.opsPerSec))
        }
        return lines.joined(separator: "\n")
    }

    public func renderHelpOverlay() -> String {
        let keys = [
            ("Tab / 1-4", "Switch view (Cgroups, Namespaces, Profiles, History)"),
            ("j / k / ↑ / ↓", "Move selection up / down"),
            ("/", "Filter cgroups or namespaces"),
            ("r", "Refresh snapshot"),
            ("d", "Toggle live host vs demo Linux cgroup v2 topology"),
            ("t", "Cycle color theme (dark, nord, amber, matrix)"),
            ("u / y", "Undo / redo sandbox profile edit"),
            ("s", "Save active config to ~/.config/cageview/"),
            ("?", "Toggle this help overlay"),
            ("q", "Quit"),
        ]
        var lines: [String] = []
        lines.append(renderHeader(title: fg(theme.accentCode, "KEYBOARD SHORTCUTS", bold: true), subtitle: "press any key to close"))
        lines.append("")
        for (k, desc) in keys {
            lines.append("  \(fg(theme.okCode, k.padding(toLength: 16, withPad: " ", startingAt: 0), bold: true)) \(desc)")
        }
        return lines.joined(separator: "\n")
    }

    private func stripANSI(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{001B}\\[[0-9;]*m", with: "", options: .regularExpression)
    }

    private func padVisible(_ s: String, to width: Int) -> String {
        let visibleLen = stripANSI(s).count
        if visibleLen >= width { return s }
        return s + String(repeating: " ", count: width - visibleLen)
    }

    private func padRight(_ s: String, _ width: Int) -> String {
        if s.count >= width { return s }
        return s + String(repeating: " ", count: width - s.count)
    }

    private func padLeft(_ s: String, _ width: Int) -> String {
        if s.count >= width { return s }
        return String(repeating: " ", count: width - s.count) + s
    }
}
