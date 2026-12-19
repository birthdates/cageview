import Foundation

public struct BenchmarkResult: Codable, Equatable, Sendable {
    public var name: String
    public var iterations: Int
    public var totalMs: Double
    public var avgMs: Double
    public var opsPerSec: Double

    public init(name: String, iterations: Int, totalMs: Double) {
        self.name = name
        self.iterations = iterations
        self.totalMs = totalMs
        self.avgMs = iterations > 0 ? totalMs / Double(iterations) : 0
        self.opsPerSec = totalMs > 0 ? (Double(iterations) / (totalMs / 1000.0)) : 0
    }
}

public struct BenchmarkSuite {
    public init() {}

    public func runAll() -> [BenchmarkResult] {
        let demo = SystemInspector.buildDemoTopology()
        let snapshot = SystemInspector().captureSnapshot(preferDemo: true)
        let encoder = JSONEncoder()
        let runner = SandboxRunner()

        var results: [BenchmarkResult] = []

        // 1. Cgroup tree traversal
        results.append(measure(name: "cgroup.tree.flatten", iterations: 20_000) {
            _ = demo.flattened().count
        })

        // 2. Namespace graph grouping
        results.append(measure(name: "namespace.graph.group", iterations: 5_000) {
            _ = snapshot.namespaceGroups().count
        })

        // 3. Profile JSON serialization
        results.append(measure(name: "profile.json.encode", iterations: 10_000) {
            _ = try? encoder.encode(ProfileLibrary.strict)
        })

        // 4. Sandbox spawn overhead (/usr/bin/true)
        results.append(measure(name: "sandbox.spawn.true", iterations: 20) {
            _ = try? runner.run(command: ["/usr/bin/true"], profile: ProfileLibrary.strict)
        })

        return results
    }

    private func measure(name: String, iterations: Int, block: () -> Void) -> BenchmarkResult {
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<iterations {
            block()
        }
        let end = DispatchTime.now().uptimeNanoseconds
        let totalMs = Double(end - start) / 1_000_000.0
        return BenchmarkResult(name: name, iterations: iterations, totalMs: totalMs)
    }
}
