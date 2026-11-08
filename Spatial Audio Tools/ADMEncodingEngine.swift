import Foundation

/// Runs ADM2JOC's bundled encoders in an isolated, writable Wine prefix.
final class ADMEncodingEngine: @unchecked Sendable {
    struct Options: Sendable {
        let input: URL
        let output: URL
        let format: ADMEncodingFormat
        let rate: Int
        let drc: String
        var presentation = "8ch"
    }

    private let resources: URL
    private let prefix = FileManager.default.temporaryDirectory.appendingPathComponent("ADMEncoding-\(UUID().uuidString)")
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    private var prepared = false

    init(resources: URL) { self.resources = resources }

    private var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["WINEPREFIX"] = prefix.path
        env["WINEDEBUG"] = "-all"
        env["WINEDLLOVERRIDES"] = "mscoree,mshtml,winevulkan,vulkan-1="
        env["WINEDLLPATH"] = resources.appendingPathComponent("wine/lib/wine/x86_64-windows").path
        env["PATH"] = resources.appendingPathComponent("wine/bin").path + ":/usr/bin:/bin"
        return env
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let running = process
        lock.unlock()
        if let running, running.isRunning { running.terminate() }
        stopWine()
    }

    func finish() {
        stopWine()
        try? FileManager.default.removeItem(at: prefix)
    }

    private func stopWine() {
        guard FileManager.default.fileExists(atPath: prefix.path) else { return }
        let server = Process()
        server.executableURL = resources.appendingPathComponent("wine/bin/wineserver")
        server.arguments = ["-k"]
        server.environment = environment
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        try? server.run()
        if server.isRunning { server.waitUntilExit() }
    }

    private func checkCancellation() throws {
        lock.lock()
        let stopped = cancelled
        lock.unlock()
        if stopped { throw CancellationError() }
    }

    private func prepare() throws {
        try checkCancellation()
        guard !prepared else { return }
        let fm = FileManager.default
        for name in ["wine/bin/wine", "wine/bin/wineserver", "engine/license.lic", "prefix/system.reg"] {
            guard fm.fileExists(atPath: resources.appendingPathComponent(name).path) else {
                throw Self.error("缺少 ADM 编码组件：\(name)")
            }
        }
        try fm.copyItem(at: resources.appendingPathComponent("prefix"), to: prefix)
        let system32 = prefix.appendingPathComponent("drive_c/windows/system32")
        try fm.removeItem(at: system32)
        try fm.createSymbolicLink(at: system32,
            withDestinationURL: resources.appendingPathComponent("wine/lib/wine/x86_64-windows"))
        // Packaging may change mtimes; the template is initialized for this exact runtime.
        let inf = resources.appendingPathComponent("wine/share/wine/wine.inf")
        if let date = try inf.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
            try Data("\(Int(date.timeIntervalSince1970))\r\n".utf8)
                .write(to: prefix.appendingPathComponent(".update-timestamp"))
        }
        prepared = true
    }

    func encode(_ options: Options, log: @Sendable (String) -> Void) throws -> String {
        try prepare()
        try checkCancellation()
        let fm = FileManager.default
        let stage = options.output.deletingLastPathComponent()
            .appendingPathComponent(".adm-\(UUID().uuidString).\(options.format.fileExtension)")
        defer { try? fm.removeItem(at: stage) }
        let inputFormat = try Self.inputFormat(options.input, format: options.format)
        let engine = resources.appendingPathComponent("engine/\(options.format.encoderBinary)")
        var args = [engine.path, "-l", resources.appendingPathComponent("engine/license.lic").path]
        switch options.format {
        case .trueHD, .trueHDAtmos:
            args += ["--presentation", options.format == .trueHDAtmos ? "atmos" : options.presentation,
                     "--loudness-management", "measure_only"]
        case .dd: args += ["-e", "dd:drc_profile=\(options.drc)"]
        case .ddp: args += ["-e", "ddp:drc_profile=\(options.drc)"]
        case .ddpBluRay:
            args += ["-e", "bluray:drc_profile=\(options.drc)", "--loudness-management", "measure_only"]
        case .ddpJOC, .ac4ims: args += ["--encoder", "drc_profile=\(options.drc)"]
        }
        args += ["--input-format", inputFormat, "-i", options.input.path, "-o", stage.path,
                 "--overwrite", "1", "--progress", "1", "--loglevel", "info"]
        if options.rate > 0 { args += ["--data-rate", String(options.rate)] }
        if inputFormat == "atmos_mezz" { args += ["--extras", "ffoa=0:offset=0"] }
        log("输入：\(options.input.lastPathComponent)\n输入模式：\(inputFormat)\n输出：\(options.output.lastPathComponent)\n")
        _ = try run(args, log: log)
        try checkCancellation()
        guard let size = try stage.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else {
            throw Self.error("编码器没有生成有效输出。")
        }
        let summary = try verify(stage, format: options.format)
        try checkCancellation()
        if fm.fileExists(atPath: options.output.path) {
            _ = try fm.replaceItemAt(options.output, withItemAt: stage)
        } else {
            try fm.moveItem(at: stage, to: options.output)
        }
        return summary
    }

    private func run(_ arguments: [String], log: @Sendable (String) -> Void) throws -> String {
        try checkCancellation()
        let task = Process()
        task.executableURL = resources.appendingPathComponent("wine/bin/wine")
        task.currentDirectoryURL = resources.appendingPathComponent("engine")
        task.environment = environment
        task.arguments = arguments
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        lock.lock()
        if cancelled { lock.unlock(); throw CancellationError() }
        do { try task.run(); process = task; lock.unlock() }
        catch { lock.unlock(); throw error }
        defer {
            lock.lock(); process = nil; lock.unlock()
            try? pipe.fileHandleForReading.close()
        }
        var tail = Data()
        var captured = Data()
        while true {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            captured.append(chunk)
            // Bound diagnostics retained during long encodes.
            if captured.count > 1_048_576 { captured = Data(captured.suffix(524_288)) }
            tail.append(chunk)
            while let end = tail.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                let line = String(decoding: tail[..<end], as: UTF8.self).replacingOccurrences(of: "\0", with: "")
                tail.removeSubrange(...end)
                if !line.isEmpty { log(line + "\n") }
            }
        }
        if !tail.isEmpty { log(String(decoding: tail, as: UTF8.self) + "\n") }
        task.waitUntilExit()
        try checkCancellation()
        let result = String(decoding: captured, as: UTF8.self).replacingOccurrences(of: "\0", with: "")
        guard task.terminationStatus == 0 else {
            throw Self.error("编码器退出码 \(task.terminationStatus)\n" + result.split(separator: "\n").suffix(12).joined(separator: "\n"))
        }
        return result
    }

    private func verify(_ url: URL, format: ADMEncodingFormat) throws -> String {
        let text = try run([resources.appendingPathComponent("engine/MediaInfo.exe").path,
                            "--Output=JSON", url.path], log: { _ in })
        guard let start = text.firstIndex(of: "{"),
              let json = try JSONSerialization.jsonObject(with: Data(text[start...].utf8)) as? [String: Any],
              let media = json["media"] as? [String: Any],
              let tracks = media["track"] as? [[String: Any]],
              let audio = tracks.first(where: { $0["@type"] as? String == "Audio" }) else {
            throw Self.error("无法验证编码输出的音频格式。")
        }
        let features = audio["Format_AdditionalFeatures"] as? String ?? ""
        let codec = audio["Format"] as? String ?? ""
        let commercial = audio["Format_Commercial_IfAny"] as? String ?? codec
        let expected: Bool
        switch format {
        case .ddpJOC: expected = codec.hasPrefix("E-AC-3") && features.contains("JOC")
        case .dd: expected = codec == "AC-3"
        case .ddp: expected = codec.hasPrefix("E-AC-3")
        case .ddpBluRay:
            // Blu-ray may combine an AC-3 core and dependent E-AC-3 substream.
            expected = codec.hasPrefix("E-AC-3") || (codec == "AC-3" && features.contains("Dep")
                && commercial.contains("Dolby Digital Plus"))
        case .trueHD: expected = codec.contains("MLP") || commercial.contains("TrueHD")
        case .trueHDAtmos: expected = commercial.contains("Atmos")
        case .ac4ims: expected = codec == "AC-4"
        }
        guard expected else { throw Self.error("输出校验失败：期望 \(format.displayName)，实际为 \(commercial)（\(codec) / \(features)）。") }
        return "校验通过：\(commercial)\(features.isEmpty ? "" : " · " + features)"
    }

    /// Walk the actual RIFF/RF64 chunk chain, including metadata after PCM.
    static func inputFormat(_ url: URL, format: ADMEncodingFormat) throws -> String {
        if ["atmos", "mxf"].contains(url.pathExtension.lowercased()) { return "atmos_mezz" }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        guard let header = try handle.read(upToCount: 12), header.count == 12,
              ["RIFF", "RF64", "BW64"].contains(String(decoding: header.prefix(4), as: UTF8.self)),
              String(decoding: header.suffix(4), as: UTF8.self) == "WAVE" else {
            throw error("请选择 ADM BWF、WAV、Atmos 或 MXF 文件。")
        }
        var offset: UInt64 = 12
        var dataSize: UInt64?
        var found = Set<String>()
        while offset <= end, end - offset >= 8 {
            try handle.seek(toOffset: offset)
            guard let chunk = try handle.read(upToCount: 8), chunk.count == 8 else { break }
            let name = String(decoding: chunk.prefix(4), as: UTF8.self)
            var size = UInt64(chunk.suffix(4).withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) })
            if name == "ds64", size >= 28,
               let ds64 = try handle.read(upToCount: 28), ds64.count == 28 {
                dataSize = ds64[8..<16].withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
            }
            if size == UInt64(UInt32.max) {
                guard name == "data", let realSize = dataSize else { throw error("无法读取 RF64 数据块长度。") }
                size = realSize
            }
            guard size <= end - offset - 8 else { throw error("WAV 数据块不完整：\(name)") }
            found.insert(name)
            offset += 8 + size + (size & 1)
        }
        if found.contains("axml") || found.contains("chna") {
            guard found.isSuperset(of: ["axml", "chna", "dbmd"]) else {
                throw error("ADM 母版缺少 axml、chna 或 dbmd 元数据；无法保留对象进行编码。")
            }
            return "atmos_mezz"
        }
        if format == .trueHDAtmos { throw error("TrueHD Atmos 需要带对象元数据的 ADM 母版。") }
        return format.wavInputFormat
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "ADMEncoding", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
