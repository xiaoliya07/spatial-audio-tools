import Foundation
import AVFoundation

@main struct ADMAudioPerformanceSmoke {
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "ADMAudioPerformance", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    static func record(_ values: [Float], channels: Int, lfe: Bool = false) -> Data {
        var data = Data(count: 16 + values.count * 4)
        data.withUnsafeMutableBytes { bytes in
            for (i, value) in [48000, channels - (lfe ? 1 : 0), values.count / channels, lfe ? 1 : 0].enumerated() {
                bytes.storeBytes(of: UInt32(value).littleEndian, toByteOffset: i * 4, as: UInt32.self)
            }
            values.withUnsafeBytes { data in bytes.baseAddress!.advanced(by: 16).copyMemory(from: data.baseAddress!, byteCount: data.count) }
        }
        return data
    }
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ADMAudioPerformance-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pcmURL = directory.appendingPathComponent("exact.pcm")
        let audio = ADMObjectAudio(url: pcmURL)
        // Cross an exact 20 ms boundary, with replay frames skipped and a partial tail.
        let first = (0..<700).flatMap { frame in [Float(frame) / 1000, -Float(frame) / 2000, Float(0.25)] }
        let replay = (0..<500).flatMap { frame in [Float(frame) / 1000, -Float(frame) / 2000, Float(0.5)] }
        try audio.append(record(first, channels: 3, lfe: true))
        try audio.append(record(replay, channels: 3, lfe: true), skippingFrames: 100)
        let expected = first + Array(replay.dropFirst(300))
        try require(try Data(contentsOf: pcmURL) == expected.withUnsafeBytes { Data($0) }, "Exact PCM samples including skipped replay")
        let peak0 = audio.peaks(at: 0, includingLFE: true)
        let peak1 = audio.peaks(at: 0.02, includingLFE: true)
        try require(peak0 == [0.699, 0.3495, 0.5] && peak1 == [0.499, 0.2495, 0.5], "Independent expected window peaks")
        try require(audio.peaks(at: 0).count == 2 && audio.snapshot.frames == 1100, "LFE and published frames")
        print("PASS exact PCM, skipped replay, full and partial 20ms peaks, LFE")
        // Exercise the ring wrap with a source larger than the remaining contiguous space.
        let ring = PlaybackPCM(names: ["L", "R"])
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 95000)!
        buffer.frameLength = 95000
        try require(ring.push(Array(repeating: 0, count: 190000)), "First ring fill")
        ring.discard(95000)
        let wrapped = (0..<3000).flatMap { frame in [Float(frame) / 10000, -Float(frame) / 10000] }
        try require(ring.push(wrapped), "Wrapped ring fill")
        ring.render(3000, UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList))
        for frame in 0..<3000 {
            try require(buffer.floatChannelData![0][frame] == wrapped[frame * 2] && buffer.floatChannelData![1][frame] == wrapped[frame * 2 + 1], "Ring wrap PCM must remain exact")
        }
        print("PASS wrapped PCM ring sample accuracy")
        // Producer scans 118 channels concurrently with UI-style snapshots.
        let concurrent = ADMObjectAudio(url: directory.appendingPathComponent("concurrent.pcm"))
        let block = record(Array(repeating: 0.125, count: 4096 * 118), channels: 118)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            defer { done.signal() }
            do { for _ in 0..<200 { try concurrent.append(block) } }
            catch { fatalError(error.localizedDescription) }
        }
        var worst = 0.0, reads = 0
        repeat {
            let start = Date.timeIntervalSinceReferenceDate
            _ = concurrent.snapshot
            _ = concurrent.peaks(at: 0)
            worst = max(worst, Date.timeIntervalSinceReferenceDate - start)
            reads += 1
        } while done.wait(timeout: .now() + 0.0005) != .success
        try require(concurrent.snapshot.frames == 200 * 4096, "All concurrent samples admitted")
        try require(worst < 0.025, "UI snapshot blocked for \(worst * 1000) ms")
        print("PASS 118-channel concurrent snapshots: \(reads) reads, worst \(worst * 1000) ms")
    }
}
