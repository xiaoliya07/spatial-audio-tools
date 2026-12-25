import Foundation
import Darwin

@main
enum ADMBWFOutputCLI {
    private struct Manifest: Decodable {
        let sampleRate: Int
        let title: String
        let tracks: [Track]

        struct Track: Decodable {
            let inputChannel: Int
            let identity: OAMDIdentity
            let updates: [OAMDUpdate]
        }
    }

    private struct PositionRecord: Decodable {
        let frameSample: Int64
        let identities: [OAMDIdentity]
        let updates: [[OAMDUpdate]]
        let trim: OAMDTrim?
    }

    private static let usage = """
        Usage:
          admbwfoutput pack PCM.s32le INPUT_CHANNELS MANIFEST.json OUTPUT.wav
          admbwfoutput truehd PCM.s32le POSITIONS.ndjson OUTPUT.wav

        pack takes interleaved S32LE PCM and a JSON manifest with sampleRate, title,
        and tracks. Each track specifies inputChannel (zero-based), identity,
        and updates in the same format as specjoc truehd-positions.
        truehd takes the 16-slot PCM from truededecode and the NDJSON emitted by
        specjoc truehd-positions. Both commands write 24-bit ADM BWF.
        """

    static func main() {
        let args = CommandLine.arguments
        do {
            switch (args.dropFirst().first, args.count) {
            case ("--help", 2), ("-h", 2):
                print(usage)
            case ("pack", 6):
                guard let channels = Int(args[3]) else { throw SpecError.invalid("input PCM channel count") }
                let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url(args[4])))
                try write(pcm: url(args[2]), inputChannels: channels, manifest: manifest, destination: url(args[5]))
            case ("truehd", 5):
                let positions = url(args[3])
                let manifest = try readTrueHDPositions(positions, title: url(args[4]).deletingPathExtension().lastPathComponent)
                try write(pcm: url(args[2]), inputChannels: 16, manifest: manifest, destination: url(args[4]))
            default:
                throw SpecError.invalid(usage)
            }
        } catch {
            FileHandle.standardError.write(Data("admbwfoutput: \(error)\n".utf8))
            exit(1)
        }
    }

    private static func url(_ path: String) -> URL { URL(fileURLWithPath: path) }

    private static func readTrueHDPositions(_ source: URL, title: String) throws -> Manifest {
        let decoder = JSONDecoder()
        var identities: [OAMDIdentity] = []
        var updates: [[OAMDUpdate]] = []
        for line in try String(contentsOf: source, encoding: .utf8).split(whereSeparator: \.isNewline) {
            let record = try decoder.decode(PositionRecord.self, from: Data(line.utf8))
            guard !record.identities.isEmpty, record.identities.count <= 16,
                  record.updates.count == record.identities.count else {
                throw SpecError.invalid("TrueHD object slot map")
            }
            try record.trim?.validateADMConversion(sample: record.frameSample)
            if identities.isEmpty {
                identities = record.identities
                updates = Array(repeating: [], count: identities.count)
            }
            guard identities == record.identities else {
                throw SpecError.unsupported("TrueHD object slot assignments change during the program")
            }
            for index in updates.indices {
                updates[index].append(contentsOf: record.updates[index])
            }
        }
        guard !identities.isEmpty else { throw SpecError.invalid("empty TrueHD object metadata") }
        let tracks = identities.indices.map {
            Manifest.Track(inputChannel: $0, identity: identities[$0], updates: updates[$0])
        }
        return Manifest(sampleRate: 48_000, title: title, tracks: tracks)
    }

    private static func write(pcm: URL, inputChannels: Int, manifest: Manifest, destination: URL) throws {
        guard (1...128).contains(inputChannels),
              manifest.tracks.allSatisfy({ (0..<inputChannels).contains($0.inputChannel) }) else {
            throw SpecError.invalid("input PCM channel mapping")
        }
        let frameBytes = inputChannels * MemoryLayout<Int32>.size
        let input = try FileHandle(forReadingFrom: pcm)
        defer { try? input.close() }
        let size = try input.seekToEnd()
        try input.seek(toOffset: 0)
        guard size > 0, size.isMultiple(of: UInt64(frameBytes)), size <= UInt64(Int64.max) else {
            throw SpecError.invalid("PCM must contain whole interleaved S32LE frames")
        }

        let document = SpecADMDocument(
            sampleRate: manifest.sampleRate,
            sampleCount: Int64(size / UInt64(frameBytes)),
            title: manifest.title,
            tracks: manifest.tracks.map { SpecADMTrack(identity: $0.identity, updates: $0.updates) }
        )
        let writer = try SpecADMBWFWriter(destination: destination, document: document, standardBWF: true)
        while writer.writtenSamples < document.sampleCount {
            let frames = Int(min(4096, document.sampleCount - writer.writtenSamples))
            let byteCount = frames * frameBytes
            var block = Data()
            while block.count < byteCount {
                guard let part = try input.read(upToCount: byteCount - block.count), !part.isEmpty else {
                    throw SpecError.invalid("PCM ended before its declared size")
                }
                block.append(part)
            }
            let channels = block.withUnsafeBytes { bytes in
                manifest.tracks.map { track in
                    (0..<frames).map { frame in
                        let offset = frame * frameBytes + track.inputChannel * MemoryLayout<Int32>.size
                        let sample = bytes.loadUnaligned(fromByteOffset: offset, as: Int32.self)
                        return Double(Int32(littleEndian: sample)) / 2_147_483_648
                    }
                }
            }
            try writer.append(channels)
        }
        try writer.finish()
    }
}
