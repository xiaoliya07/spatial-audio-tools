import Foundation

/// Only the conventional PCM stage uses the bundled AC-3/E-AC-3 decoder.
/// SpecJOC parses the dependent frame and reconstructs the object scene.
final class DiscPCM {
    private let file: FileHandle
    private let directory: URL
    init(_ input: SpecEAC3Input, firstFrame: Int = 0) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        directory = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            let source = folder.appendingPathComponent("paired.ec3")
            let output = folder.appendingPathComponent("downmix.f32")
            try Data().write(to: source)
            let writer = try FileHandle(forWritingTo: source)
            for index in input.frames.indices {
                try writer.write(contentsOf: input.accessUnit(index))
            }
            try writer.close()
            let task = Process()
            let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
            task.executableURL = root.appendingPathComponent("OpenJOC/ffmpeg")
            task.arguments = ["-nostdin","-v","error","-xerror","-drc_scale","0","-i",source.path,
                              "-map","0:a:0","-f","f32le",output.path]
            try task.run()
            task.waitUntilExit()
            guard task.terminationStatus == 0,
                  try output.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(input.sampleCount)*32 else {
                throw SpecError.invalid("Blu-ray PCM channel count or duration")
            }
            file = try FileHandle(forReadingFrom: output)
            try file.seek(toOffset: UInt64(firstFrame) * 1536 * 32)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    deinit {
        try? file.close()
        try? FileManager.default.removeItem(at: directory)
    }

    static func read(_ raw: Data, decoder: inout EAC3PCMDecoder, disc: DiscPCM?) throws -> EAC3PCMFrame {
        if let disc { return try disc.next(skips: decoder.metadata(raw).skips) }
        return try decoder.decode(raw)
    }

    private func next(skips: [Range<Int>]) throws -> EAC3PCMFrame {
        let size = 1536 * 8 * 4
        guard let bytes = try file.read(upToCount: size), bytes.count == size else {
            throw SpecError.invalid("short Blu-ray PCM frame")
        }
        let channels = bytes.withUnsafeBytes { buffer in
            (0..<8).map { channel in
                (0..<1536).map { sample in Double(buffer.loadUnaligned(fromByteOffset: (sample*8+channel)*4, as: Float.self)) }
            }
        }
        return EAC3PCMFrame(sampleRate: 48000, labels: ["L","R","C","LFE","Ls","Rs","Tfl","Tfr"],
                            channels: channels, skips: skips)
    }
}
