import Foundation

enum SpecOutput {
    /// Foundation forbids combining .atomic and .withoutOverwriting. Use a
    /// unique sibling and a non-replacing move for an atomic, new-file publish.
    static func writeNew(_ data: Data, to destination: URL) throws {
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw SpecError.invalid("output already exists") }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".specjoc-\(UUID().uuidString).partial")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try data.write(to: temporary, options: .withoutOverwriting)
        try FileManager.default.moveItem(at: temporary, to: destination)
    }
}
