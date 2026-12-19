import XCTest
@testable import CageViewCore

final class CageViewTests: XCTestCase {
    func testDemoTopologyCountsAndFlattening() {
        let root = SystemInspector.buildDemoTopology()
        XCTAssertGreaterThan(root.totalNodeCount(), 5)
        XCTAssertGreaterThan(root.totalProcessCount(), 5)
        let flat = root.flattened()
        XCTAssertEqual(flat.first?.depth, 0)
        XCTAssertEqual(flat.first?.node.path, "/")
    }

    func testNamespaceGrouping() {
        let snapshot = SystemInspector().captureSnapshot(preferDemo: true)
        let groups = snapshot.namespaceGroups()
        XCTAssertNotNil(groups[.pid])
        XCTAssertNotNil(groups[.net])
        XCTAssertNotNil(groups[.mnt])
        XCTAssertGreaterThan(groups[.pid]?.count ?? 0, 1)
    }

    func testParsePSOutput() {
        let sample = """
          101     1 root  1.5  20480 S /sbin/launchd
          202   101 liam 12.0 102400 R /usr/bin/swift build
          303   101 liam  0.2   8192 S /Applications/Safari.app/Contents/MacOS/Safari
        """
        let entries = SystemInspector.parsePSOutput(sample, limit: 10)
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries.first?.pid, 202)
        XCTAssertEqual(entries.first?.cgroupPath, "/sandbox.slice/dev-tools.scope")
    }

    func testProfileValidation() {
        var valid = ProfileLibrary.strict
        XCTAssertNoThrow(try valid.validate())

        valid.limits.maxMemoryMB = 0
        XCTAssertThrowsError(try valid.validate())

        valid = ProfileLibrary.strict
        valid.name = "   "
        XCTAssertThrowsError(try valid.validate())
    }

    func testUndoRedoStack() {
        var stack = UndoStack(initial: ProfileLibrary.strict)
        XCTAssertFalse(stack.canUndo)
        XCTAssertFalse(stack.canRedo)

        stack.push(ProfileLibrary.worker)
        stack.push(ProfileLibrary.devShell)
        XCTAssertEqual(stack.undoCount, 2)

        XCTAssertEqual(stack.undo()?.name, "worker")
        XCTAssertEqual(stack.undo()?.name, "strict")
        XCTAssertTrue(stack.canRedo)
        XCTAssertEqual(stack.redo()?.name, "worker")
    }

    func testSBPLAndRlimitGeneration() {
        let sbpl = SandboxRunner.generateSBPLProfile(for: ProfileLibrary.networkIsolated)
        XCTAssertTrue(sbpl.contains("(deny network*)"))
        XCTAssertTrue(sbpl.contains("(deny file-write*"))

        let rlimit = SandboxRunner.buildRlimitPrefix(for: ProfileLibrary.strict)
        XCTAssertTrue(rlimit.contains("ulimit -t 5"))
        XCTAssertTrue(rlimit.contains("ulimit -n 64"))
    }

    func testSandboxRunnerEchoAndEnvIsolation() throws {
        var profile = ProfileLibrary.strict
        profile.customEnv = ["TEST_TOKEN": "cageview_ok"]
        let result = try SandboxRunner().run(
            command: ["/bin/sh", "-c", "echo $TEST_TOKEN:$CAGEVIEW_SANDBOX"],
            profile: profile
        )
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertFalse(result.timedOut)
        XCTAssertTrue(result.stdout.contains("cageview_ok:strict"))
    }

    func testSandboxRunnerTimeout() throws {
        var profile = ProfileLibrary.strict
        profile.limits.timeoutSeconds = 0.3
        let result = try SandboxRunner().run(
            command: ["/bin/sleep", "5"],
            profile: profile
        )
        XCTAssertTrue(result.timedOut)
        XCTAssertEqual(result.exitCode, 124)
    }

    func testConfigStorePersistence() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cageview-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = ConfigStore(baseDirectory: tmp)
        var cfg = AppConfig(activeThemeName: "nord", activeProfileName: "worker", preferDemoTopology: true)
        try store.saveConfig(cfg)
        cfg = store.loadConfig()
        XCTAssertEqual(cfg.activeThemeName, "nord")
        XCTAssertEqual(cfg.activeProfileName, "worker")
        XCTAssertTrue(cfg.preferDemoTopology)

        try store.appendHistory(HistoryEntry(profileName: "strict", commandLine: "echo hi", exitCode: 0, timedOut: false, durationMs: 4.2))
        XCTAssertEqual(store.loadHistory().count, 1)

        try store.saveProfile(ProfileLibrary.worker)
        XCTAssertEqual(store.loadCustomProfiles().count, 1)
    }

    func testRendererOutput() {
        let renderer = Renderer(theme: .dark, useColor: false)
        let snap = SystemInspector().captureSnapshot(preferDemo: true)
        let tree = renderer.renderSnapshot(snap, activeTab: "cgroups")
        XCTAssertTrue(tree.contains("CAGEVIEW"))
        XCTAssertTrue(tree.contains("api-gw.scope"))

        let ns = renderer.renderSnapshot(snap, activeTab: "namespaces")
        XCTAssertTrue(ns.contains("PID"))
        XCTAssertTrue(ns.contains("NET"))

        XCTAssertEqual(Renderer.formatBytes(1024 * 1024), "1.0 MB")
    }

    func testBenchmarkSuiteRuns() {
        let results = BenchmarkSuite().runAll()
        XCTAssertEqual(results.count, 4)
        for r in results {
            XCTAssertGreaterThanOrEqual(r.totalMs, 0)
            XCTAssertGreaterThan(r.iterations, 0)
        }
    }
}
