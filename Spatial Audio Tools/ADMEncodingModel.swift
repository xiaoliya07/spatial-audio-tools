import AppKit
import Combine
import UniformTypeIdentifiers

@MainActor
final class ADMEncodingModel: ObservableObject {
    struct Item: Identifiable {
        let id = UUID()
        let url: URL
        var status = "等待编码"
        var progress = 0.0
        var output: URL?
    }
    @Published var format: ADMEncodingFormat = .ddpJOC {
        didSet { rate = format.defaultDataRate }
    }
    @Published var rate = 768
    @Published var drc = "film_light"
    @Published var presentation = "8ch"
    @Published var items: [Item] = []
    @Published var folder: URL?
    @Published var busy = false
    @Published var cancelling = false
    @Published var status = "添加 ADM BWF 或多声道 WAV 开始编码"
    @Published var log = ""
    @Published var confirmOverwrite = false
    private var worker: ADMEncodingEngine?

    var outputFolder: URL? { folder ?? items.first?.url.deletingLastPathComponent() }

    func add(_ urls: [URL]) {
        guard !busy else { return }
        let fm = FileManager.default
        var candidates: [URL] = []
        for url in urls {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                    candidates += enumerator.compactMap { $0 as? URL }.filter { Self.accepts($0) }.sorted { $0.path < $1.path }
                }
            } else if Self.accepts(url) { candidates.append(url) }
        }
        for url in candidates where !items.contains(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) {
            items.append(Item(url: url))
        }
        status = candidates.isEmpty ? "未找到支持的 WAV、Atmos 或 MXF 文件" : "已添加 \(items.count) 个文件"
    }

    private static func accepts(_ url: URL) -> Bool {
        ["wav", "bwf", "atmos", "mxf"].contains(url.pathExtension.lowercased())
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = ["wav", "bwf", "atmos", "mxf"].compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK { folder = panel.url }
    }

    func destination(for item: Item) -> URL {
        (folder ?? item.url.deletingLastPathComponent())
            .appendingPathComponent(item.url.deletingPathExtension().lastPathComponent + "_" + format.rawValue)
            .appendingPathExtension(format.fileExtension)
    }

    func start(replacing: Bool = false) {
        guard !busy, !items.isEmpty else { return }
        let destinations = items.map { destination(for: $0) }
        guard Set(destinations.map(\.standardizedFileURL)).count == destinations.count else {
            status = "输出文件名重复，请移除同名文件或分别编码。"
            return
        }
        if !replacing && destinations.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            confirmOverwrite = true
            return
        }
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("ADMEncoder") else { return }
        let worker = ADMEncodingEngine(resources: root)
        self.worker = worker
        busy = true
        cancelling = false
        log = ""
        let batch = items.map { ($0.id, ADMEncodingEngine.Options(input: $0.url, output: destination(for: $0),
            format: format, rate: rate, drc: drc, presentation: presentation)) }
        for index in items.indices {
            items[index].status = "等待编码"
            items[index].progress = 0
            items[index].output = nil
        }
        Task {
            for (id, options) in batch {
                if cancelling { break }
                update(id, status: "正在编码…", progress: 0)
                status = "正在编码：\(options.input.lastPathComponent)"
                do {
                    let summary = try await Task.detached(priority: .utility) {
                        try worker.encode(options) { [weak self] text in
                            Task { @MainActor in self?.receive(text, id: id) }
                        }
                    }.value
                    update(id, status: "已完成", progress: 1, output: options.output)
                    append(summary + "\n")
                } catch is CancellationError {
                    update(id, status: "已取消", progress: 0)
                    break
                } catch {
                    update(id, status: "编码失败", progress: 0)
                    append("错误：\(error.localizedDescription)\n")
                }
            }
            await Task.detached(priority: .utility) { worker.finish() }.value
            let wasCancelled = cancelling
            self.worker = nil
            busy = false
            cancelling = false
            status = wasCancelled ? "已取消编码" : "编码结束：\(items.filter { $0.output != nil }.count)/\(items.count) 个成功"
        }
    }

    func cancel() {
        guard busy, !cancelling, let worker else { return }
        cancelling = true
        status = "正在取消编码…"
        Task.detached(priority: .utility) { worker.cancel() }
    }

    private func update(_ id: UUID, status: String, progress: Double, output: URL? = nil) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].status = status
        items[index].progress = progress
        items[index].output = output
    }

    private func receive(_ text: String, id: UUID) {
        append(text)
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].status == "正在编码…" else { return }
        if let match = text.range(of: #"\d+(?:\.\d+)?\s*%"#, options: .regularExpression),
           let value = Double(text[match].replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)) {
            items[index].progress = min(0.99, max(0, value / 100))
        }
    }

    private func append(_ text: String) {
        log += text
        if log.count > 80_000 { log = String(log.suffix(60_000)) }
    }
}
