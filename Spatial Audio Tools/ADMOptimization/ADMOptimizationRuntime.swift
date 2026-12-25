import Foundation

enum ADMOptimizationRuntime {
    static var root: URL {
        Bundle.main.resourceURL!.appendingPathComponent("ADMOptimizer", isDirectory: true)
    }

    static var executable: URL { root.appendingPathComponent("run-python") }
}
