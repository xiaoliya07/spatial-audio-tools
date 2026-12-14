import Foundation

struct TrueHDSpatialCapture: Sendable {
    let elements: CoreMeterSamples
    let tracks: [ADMObjectTrack]
    let lfeSlots: Set<Int>

    func elementName(at slot: Int) -> String {
        lfeSlots.contains(slot) ? "LFE" : elements.names[slot]
    }

    func position(at time: Double, slot: Int) -> ADMObjectPosition? {
        guard !lfeSlots.contains(slot), tracks.indices.contains(slot) else { return nil }
        return tracks[slot].position(at: time)
    }

    func level(at time: Double, slot: Int) -> Float {
        let window = Int(max(0, time) / elements.interval)
        guard elements.peaks.indices.contains(window), elements.names.indices.contains(slot) else { return 0 }
        return elements.peaks[window][slot]
    }

    private struct Record: Decodable {
        struct Update: Decodable {
            struct Target: Decodable {
                let active: Bool
                let x, y, z, width, depth, height: Double
            }
            let sample: Int64
            let rampSamples: Int
            let target: Target
        }
        struct Identity: Decodable {
            struct Bed: Decodable { let label: String }
            let bed: Bed?
        }
        let identities: [Identity]
        let updates: [[Update]]
    }

    static func read(file: URL, track: Int, resources: URL, duration: Double? = nil,
                     onProgress: (@Sendable (Self) -> Void)? = nil) throws -> Self {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pcm = folder.appendingPathComponent("elements.pcm")
        let metadata = folder.appendingPathComponent("metadata.txt")
        let positions = folder.appendingPathComponent("positions.ndjson")
        FileManager.default.createFile(atPath: positions.path, contents: nil)
        let output = try FileHandle(forWritingTo: positions)
        defer { try? output.close() }
        let helper = resources.appendingPathComponent(TrueHDInput.decoderExecutableName)
        let captureArguments = [
            "--truehd-atmos", "--truehd-objects-only", "--track", String(track),
            "--dolby-root", resources.appendingPathComponent("DRPCore").path,
            "--truehd-object-pcm", pcm.path
        ]
        var limitedArguments: [String] = []
        if let duration, duration.isFinite, duration > 0 {
            limitedArguments = ["--truehd-object-duration", String(format: "%.3f", duration)]
        }
        let inputArguments = [file.path, "-", "2.0"]
        var nextPreview = 0.5
        do {
            try run(helper, captureArguments + limitedArguments + ["--truehd-object-metadata", metadata.path] + inputArguments,
                    output: .nullDevice) {
                guard let onProgress, let size = try? pcm.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                      Double(size) / (48_000 * 16 * 4) >= nextPreview,
                      let capture = try? readPartial(pcm, metadata: metadata, resources: resources,
                                                     folder: folder) else { return }
                onProgress(capture)
                let coverage = Double(capture.elements.peaks.count) * capture.elements.interval
                nextPreview = coverage < 15 ? min(15, coverage + 2) : coverage + 5
            }
        } catch {
            try Task.checkCancellation()
            throw error
        }
        let sourcePCM = try FileHandle(forReadingFrom: pcm)
        let pcmBytes = try sourcePCM.seekToEnd()
        try? sourcePCM.close()
        let sourceFrameBytes = 16 * MemoryLayout<Int32>.size
        guard pcmBytes > 0, pcmBytes.isMultiple(of: UInt64(sourceFrameBytes)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let duration = Double(pcmBytes / UInt64(sourceFrameBytes)) / 48_000
        try run(resources.appendingPathComponent("SpecJOC/specjoc"),
                ["truehd-positions", metadata.path], output: output)
        let (tracks, lfeSlots, channelCount) = try readTracks(positions, duration: duration)
        let elements = try CoreMeterSamples.readTrueHDElements(pcm, channelCount: channelCount)
        return Self(elements: elements, tracks: tracks, lfeSlots: lfeSlots)
    }

    private static func readPartial(_ pcm: URL, metadata: URL, resources: URL, folder: URL) throws -> Self {
        let size = try FileManager.default.attributesOfItem(atPath: pcm.path)[.size] as? NSNumber
        let frameBytes = 16 * MemoryLayout<Int32>.size
        guard let size, size.intValue >= frameBytes * 2400,
              size.intValue.isMultiple(of: frameBytes) else { throw CocoaError(.fileReadUnknown) }
        let duration = Double(size.intValue / frameBytes) / 48_000
        let raw = try Data(contentsOf: metadata)
        guard let lastRecord = raw.lastIndex(of: 10) else { throw CocoaError(.fileReadUnknown) }
        let completeMetadata = folder.appendingPathComponent("metadata-preview.txt")
        let positions = folder.appendingPathComponent("positions-preview.ndjson")
        try Data(raw[...lastRecord]).write(to: completeMetadata, options: .atomic)
        try? FileManager.default.removeItem(at: positions)
        guard FileManager.default.createFile(atPath: positions.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let positionOutput = try FileHandle(forWritingTo: positions)
        defer { try? positionOutput.close() }
        try run(resources.appendingPathComponent("SpecJOC/specjoc"),
                ["truehd-positions", completeMetadata.path], output: positionOutput)
        let (tracks, lfeSlots, channelCount) = try readTracks(positions, duration: duration)
        let elements = try CoreMeterSamples.readTrueHDElements(pcm, channelCount: channelCount)
        return Self(elements: elements, tracks: tracks, lfeSlots: lfeSlots)
    }

    private static func readTracks(_ positions: URL, duration: Double) throws -> ([ADMObjectTrack], Set<Int>, Int) {
        var tracks: [ADMObjectTrack] = []
        var lfeSlots: Set<Int> = []
        var channelCount = 0
        let decoder = JSONDecoder()
        for line in try String(contentsOf: positions, encoding: .utf8).split(separator: "\n") {
            try Task.checkCancellation()
            let record = try decoder.decode(Record.self, from: Data(line.utf8))
            guard !record.identities.isEmpty, record.identities.count <= 16,
                  record.updates.count <= record.identities.count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            channelCount = max(channelCount, record.identities.count)
            while tracks.count < record.identities.count {
                let index = tracks.count
                tracks.append(ADMObjectTrack(id: "truehd.oamd.\(index)", name: "OAMD \(index + 1)", blocks: []))
            }
            for (index, updates) in record.updates.enumerated() {
                if record.identities.indices.contains(index),
                   record.identities[index].bed?.label.contains("LFE") == true {
                    lfeSlots.insert(index)
                    continue
                }
                for update in updates {
                    let time = Double(update.sample) / 48_000
                    let last = tracks[index].blocks.count - 1
                    if last >= 0 {
                        tracks[index].blocks[last].duration = min(tracks[index].blocks[last].duration,
                            max(0, time - tracks[index].blocks[last].start))
                    }
                    let point = update.target
                    if point.active {
                        tracks[index].blocks.append(ADMObjectBlock(start: time, duration: max(0, duration - time),
                            interpolation: Double(update.rampSamples) / 48_000,
                            x: 2 * point.x - 1, y: 1 - 2 * point.y, z: point.z,
                            extent: SIMD3(point.width, point.depth, point.height)))
                    }
                }
            }
        }
        guard channelCount > 0, tracks.count == channelCount else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return (tracks, lfeSlots, channelCount)
    }

    private static func run(_ executable: URL, _ arguments: [String], output: FileHandle,
                            onProgress: (() -> Void)? = nil) throws {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        var lastProgress = Date.timeIntervalSinceReferenceDate
        while process.isRunning {
            if Task.isCancelled { process.terminate(); break }
            let now = Date.timeIntervalSinceReferenceDate
            if now - lastProgress >= 0.4 {
                onProgress?()
                lastProgress = now
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        process.waitUntilExit()
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
    }
}
