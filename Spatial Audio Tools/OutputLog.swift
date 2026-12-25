import Foundation
import Combine

enum OutputLogLevel: String, CaseIterable, Identifiable, Sendable {
    case debug = "DEBUG", info = "INFO", warning = "WARN", error = "ERROR"
    var id: String { rawValue }
    var priority: Int { Self.allCases.firstIndex(of: self)! }
}

struct OutputLogEntry {
    let level: OutputLogLevel
    let text: String
}

/// Pipe reads can split a UTF-8 character or line. Decode only complete lines.
final class EngineLogStream: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()

    func consume(_ data: Data, final: Bool = false) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        pending.append(data)
        var lines: [String] = []
        while let end = pending.firstIndex(where: { $0 == 10 || $0 == 13 }) {
            lines.append(String(decoding: pending[..<end], as: UTF8.self))
            pending.removeSubrange(...end)
        }
        if final, !pending.isEmpty {
            lines.append(String(decoding: pending, as: UTF8.self))
            pending.removeAll()
        }
        // Bound malformed output without line separators to 64 KiB.
        if pending.count > 65_536 {
            lines.append(String(decoding: pending, as: UTF8.self))
            pending.removeAll()
        }
        return lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

@MainActor
final class OutputLogStore {
    private var entries: [OutputLogEntry] = []
    var hasEntries: Bool { !entries.isEmpty }
    private var characterCount = 0
    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        // Two fractional digits (hundredths), using the local time zone.
        formatter.dateFormat = "yyyy/MM/dd HH:mm:ss.SS"
        return formatter
    }()

    func clear() { entries.removeAll(); characterCount = 0 }

    func append(_ text: String, module: String, level: OutputLogLevel = .info) {
        for raw in text.split(whereSeparator: \.isNewline) {
            var message = String(raw).trimmingCharacters(in: .whitespaces)
            guard !message.isEmpty else { continue }
            var severity = level
            // Only explicit prefixes imply severity. stderr alone is not an error.
            for (prefix, detected) in [("[DEBUG]", OutputLogLevel.debug), ("[INFO]", .info),
                                       ("[WARN]", .warning), ("[WARNING]", .warning),
                                       ("[ERROR]", .error), ("[FATAL]", .error)] {
                if message.uppercased().hasPrefix(prefix) {
                    severity = detected
                    message = String(message.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                    break
                }
            }
            let lower = message.lowercased()
            if lower.hasPrefix("progress=") { severity = .debug }
            if lower.hasPrefix("openjoc[") {
                if lower.hasPrefix("openjoc[warning]") { severity = .warning }
                else if lower.hasPrefix("openjoc[debug]") { severity = .debug }
                else if !lower.hasPrefix("openjoc[info]") { severity = .error }
            }
            let line = "\(formatter.string(from: Date())) [\(severity.rawValue)] \(module):\(message)"
            entries.append(OutputLogEntry(level: severity, text: line))
            characterCount += line.count
        }
        // Drop whole records rather than cutting a timestamp or error in half.
        while characterCount > 240_000, entries.count > 1 {
            characterCount -= entries.removeFirst().text.count
        }
    }

    func text(minimum: OutputLogLevel) -> String {
        entries.lazy.filter { $0.level.priority >= minimum.priority }.map(\.text).joined(separator: "\n")
    }
}

/// Observe logs separately so decoder output never invalidates meter hosts.
@MainActor
final class DecoderOutputLog: ObservableObject {
    @Published private(set) var text = ""
    @Published private(set) var hasEntries = false
    @Published var minimumLevel: OutputLogLevel = .info {
        didSet { flush() }
    }
    private let store = OutputLogStore()
    private var refresh: Task<Void, Never>?

    func append(_ message: String, module: String, level: OutputLogLevel = .info) {
        store.append(message, module: module, level: level)
        if !hasEntries { hasEntries = true }
        if level == .error { flush(); return }
        guard refresh == nil else { return }
        refresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    func flush() {
        refresh?.cancel(); refresh = nil
        text = store.text(minimum: minimumLevel)
    }

    func clear() {
        refresh?.cancel(); refresh = nil
        store.clear(); text = ""; hasEntries = false
    }
}
