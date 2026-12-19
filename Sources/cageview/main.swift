import Foundation
import CageViewCore

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

let appVersion = "0.1.0"

func printUsage() {
    print("""
    cageview v\(appVersion) — zero-dependency container/process sandbox runner & cgroup/namespace explorer

    USAGE:
      cageview [command] [options]

    COMMANDS:
      tui                          Launch interactive TUI dashboard (default if TTY)
      demo                         Render the preloaded Linux cgroup v2 & namespace topology
      inspect [--demo] [--ns]      Inspect live host processes or demo topology
      run [--profile NAME] -- CMD  Run a command inside an isolated sandbox profile
      profile [list|show NAME]     List or inspect sandbox profiles
      history                      Show recent sandbox execution history
      export <path.json> [--demo]  Export system snapshot to JSON
      themes                       List available color themes
      bench                        Run the built-in performance benchmark suite
      help                         Show this help message
      --version                    Print version
    """)
}

func runInteractiveTUI(store: ConfigStore) {
    var config = store.loadConfig()
    let themes = store.loadThemes()
    var themeIdx = themes.firstIndex(where: { $0.name == config.activeThemeName }) ?? 0
    let inspector = SystemInspector()
    var preferDemo = config.preferDemoTopology
    var snapshot = inspector.captureSnapshot(preferDemo: preferDemo)
    let customProfiles = store.loadCustomProfiles()
    let allProfiles = ProfileLibrary.all(including: customProfiles)
    var profileEditor = UndoStack(initial: allProfiles.first(where: { $0.name == config.activeProfileName }) ?? ProfileLibrary.strict)
    let tabs = ["cgroups", "namespaces", "profiles", "history"]
    var tabIdx = 0
    var selectedIdx = 0
    var filter = ""
    var showHelp = false
    var statusMessage = "Press ? for shortcuts • q to quit"

    var origTerm = termios()
    tcgetattr(STDIN_FILENO, &origTerm)
    var raw = origTerm
    raw.c_lflag &= ~tcflag_t(ECHO | ICANON)
    tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)

    defer {
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &origTerm)
        print("\u{001B}[?1049l\u{001B}[?25h", terminator: "")
        fflush(stdout)
    }

    print("\u{001B}[?1049h\u{001B}[?25l", terminator: "")

    func draw() {
        let renderer = Renderer(theme: themes[themeIdx], useColor: true)
        print("\u{001B}[2J\u{001B}[H", terminator: "")
        if showHelp {
            print(renderer.renderHelpOverlay())
        } else {
            let tab = tabs[tabIdx]
            if tab == "profiles" {
                print(renderer.renderHeader(title: "CAGEVIEW", subtitle: "\(snapshot.hostname) • theme: \(themes[themeIdx].name)"))
                print("")
                print(renderer.renderProfiles(allProfiles, activeName: profileEditor.current.name, undoCount: profileEditor.undoCount, redoCount: profileEditor.redoCount))
            } else if tab == "history" {
                print(renderer.renderHeader(title: "CAGEVIEW", subtitle: "\(snapshot.hostname) • theme: \(themes[themeIdx].name)"))
                print("")
                print(renderer.renderHistory(store.loadHistory()))
            } else {
                print(renderer.renderSnapshot(snapshot, filter: filter, selectedIndex: selectedIdx, activeTab: tab))
            }
        }
        print("\n  \u{001B}[38;5;\(themes[themeIdx].mutedCode)m\(statusMessage)\u{001B}[0m")
        fflush(stdout)
    }

    draw()

    var buf = [UInt8](repeating: 0, count: 8)
    while true {
        let n = read(STDIN_FILENO, &buf, buf.count)
        guard n > 0 else { break }

        if showHelp {
            showHelp = false
            draw()
            continue
        }

        let first = buf[0]
        if first == 27 && n >= 3 && buf[1] == 91 {
            // Arrow keys
            if buf[2] == 65 { // up
                selectedIdx = max(0, selectedIdx - 1)
            } else if buf[2] == 66 { // down
                selectedIdx = min(max(0, snapshot.rootCgroup.flattened().count - 1), selectedIdx + 1)
            }
            draw()
            continue
        }

        guard let ch = UnicodeScalar(Int(first)).map(Character.init) else { continue }
        switch ch {
        case "q":
            return
        case "?":
            showHelp = true
        case "\t":
            tabIdx = (tabIdx + 1) % tabs.count
            statusMessage = "Switched to \(tabs[tabIdx])"
        case "1": tabIdx = 0
        case "2": tabIdx = 1
        case "3": tabIdx = 2
        case "4": tabIdx = 3
        case "k":
            selectedIdx = max(0, selectedIdx - 1)
        case "j":
            selectedIdx = min(max(0, snapshot.rootCgroup.flattened().count - 1), selectedIdx + 1)
        case "r":
            snapshot = inspector.captureSnapshot(preferDemo: preferDemo)
            statusMessage = "Snapshot refreshed (\(snapshot.sourceLabel))"
        case "d":
            preferDemo.toggle()
            snapshot = inspector.captureSnapshot(preferDemo: preferDemo)
            selectedIdx = 0
            statusMessage = preferDemo ? "Showing demo Linux cgroup v2 topology" : "Showing live host processes"
        case "t":
            themeIdx = (themeIdx + 1) % themes.count
            config.activeThemeName = themes[themeIdx].name
            statusMessage = "Theme: \(themes[themeIdx].name)"
        case "u":
            if profileEditor.undo() != nil {
                statusMessage = "Undo profile -> \(profileEditor.current.name)"
            } else {
                statusMessage = "Nothing to undo"
            }
        case "y":
            if profileEditor.redo() != nil {
                statusMessage = "Redo profile -> \(profileEditor.current.name)"
            } else {
                statusMessage = "Nothing to redo"
            }
        case "s":
            config.preferDemoTopology = preferDemo
            config.activeProfileName = profileEditor.current.name
            do {
                try store.saveConfig(config)
                statusMessage = "Saved config to ~/.config/cageview/config.json"
            } catch {
                statusMessage = "Save error: \(error.localizedDescription)"
            }
        case "/":
            tcsetattr(STDIN_FILENO, TCSAFLUSH, &origTerm)
            print("\n  Filter: ", terminator: "")
            fflush(stdout)
            if let line = readLine() {
                filter = line.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
            statusMessage = filter.isEmpty ? "Filter cleared" : "Filter set: \(filter)"
        default:
            break
        }
        draw()
    }
}

func main() {
    let args = Array(CommandLine.arguments.dropFirst())
    let store = ConfigStore()
    let config = store.loadConfig()
    let themes = store.loadThemes()
    let activeTheme = themes.first(where: { $0.name == config.activeThemeName }) ?? .dark
    let renderer = Renderer(theme: activeTheme, useColor: isatty(STDOUT_FILENO) == 1)

    let command = args.first ?? (isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1 ? "tui" : "demo")

    switch command {
    case "--version", "-v", "version":
        print("cageview \(appVersion)")

    case "help", "--help", "-h":
        printUsage()

    case "demo":
        let snap = SystemInspector().captureSnapshot(preferDemo: true)
        print(renderer.renderSnapshot(snap, activeTab: args.contains("--ns") ? "namespaces" : "cgroups"))

    case "inspect":
        let demo = args.contains("--demo")
        let snap = SystemInspector().captureSnapshot(preferDemo: demo)
        let tab = args.contains("--ns") ? "namespaces" : "cgroups"
        print(renderer.renderSnapshot(snap, activeTab: tab))

    case "themes":
        for t in themes {
            let mark = t.name == activeTheme.name ? "*" : " "
            print(" \(mark) \(t.name)")
        }

    case "profile":
        let sub = args.dropFirst().first ?? "list"
        let profiles = ProfileLibrary.all(including: store.loadCustomProfiles())
        if sub == "show", let name = args.dropFirst(2).first {
            guard let p = profiles.first(where: { $0.name == name }) else {
                fputs("Error: unknown profile '\(name)'\n", stderr)
                exit(1)
            }
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? enc.encode(p), let text = String(data: data, encoding: .utf8) {
                print(text)
            }
        } else {
            print(renderer.renderProfiles(profiles, activeName: config.activeProfileName))
        }

    case "history":
        print(renderer.renderHistory(store.loadHistory()))

    case "export":
        guard let path = args.dropFirst().first else {
            fputs("Error: missing output path. Usage: cageview export <path.json> [--demo]\n", stderr)
            exit(1)
        }
        let demo = args.contains("--demo")
        let snap = SystemInspector().captureSnapshot(preferDemo: demo)
        do {
            try store.exportJSON(snap, to: path)
            print("Exported snapshot (\(snap.sourceLabel)) to \(path)")
        } catch {
            fputs("Error exporting snapshot: \(error.localizedDescription)\n", stderr)
            exit(1)
        }

    case "bench":
        let results = BenchmarkSuite().runAll()
        print(renderer.renderBenchmarks(results))

    case "run":
        var profileName = config.activeProfileName
        var cmdStartIdx: Int?
        var i = 1
        while i < args.count {
            if args[i] == "--profile", i + 1 < args.count {
                profileName = args[i + 1]
                i += 2
                continue
            }
            if args[i] == "--" {
                cmdStartIdx = i + 1
                break
            }
            cmdStartIdx = i
            break
        }
        guard let start = cmdStartIdx, start < args.count else {
            fputs("Error: missing command. Usage: cageview run [--profile NAME] -- <command> [args...]\n", stderr)
            exit(1)
        }
        let cmd = Array(args[start...])
        let profiles = ProfileLibrary.all(including: store.loadCustomProfiles())
        guard let profile = profiles.first(where: { $0.name == profileName }) else {
            fputs("Error: unknown profile '\(profileName)'. Run 'cageview profile list' to see available profiles.\n", stderr)
            exit(1)
        }
        do {
            let result = try SandboxRunner().run(command: cmd, profile: profile)
            try? store.appendHistory(HistoryEntry(
                profileName: profile.name,
                commandLine: cmd.joined(separator: " "),
                exitCode: result.exitCode,
                timedOut: result.timedOut,
                durationMs: result.durationMs
            ))
            print(renderer.renderRunResult(result))
            exit(result.exitCode)
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }

    case "tui":
        runInteractiveTUI(store: store)

    default:
        fputs("Error: unknown command '\(command)'. Run 'cageview help' for usage.\n", stderr)
        exit(1)
    }
}

main()
