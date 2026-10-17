import Foundation

/// Native AVS3 channel decoder. Probe validates frame headers and CRCs without
/// decoding the song; PCM streaming and export share the same speaker order.
enum AudioVividDecoder {
    struct Info: Decodable, Sendable {
        let sampleRate: Int
        let channels: Int
        let frames: Int
        let duration: Double
        let channelOrder: String

        func supports(_ speakers: [String]) -> Bool {
            let source = Set(channelOrder.split(separator: ",").map(String.init))
            return speakers == ["C"] || (!speakers.isEmpty && Set(speakers).isSubset(of: source))
        }
    }

    static func executable(in resources: URL) -> URL {
        resources.appendingPathComponent("AudioVivid/vivid")
    }

    static func isCandidate(_ url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        var bytes = [UInt8](file.readData(ofLength: 612))
        if bytes.starts(with: [0xff, 0xf2]) { return true }
        let isTransport = [188, 192, 204].contains { size in
            let prefix = size == 192 ? 4 : 0
            return bytes.count > prefix + size * 2 && bytes[prefix] == 0x47 &&
                bytes[prefix + size] == 0x47 && bytes[prefix + size * 2] == 0x47
        }
        guard isTransport else { return false }
        bytes.append(contentsOf: file.readData(ofLength: 1_048_576 - bytes.count))
        // Recognize AV3A PES payloads in TS, M2TS and 204-byte transport streams.
        for size in [188, 192, 204] {
            let prefix = size == 192 ? 4 : 0
            guard bytes.count > prefix + size * 2, bytes[prefix] == 0x47,
                  bytes[prefix + size] == 0x47, bytes[prefix + size * 2] == 0x47 else { continue }
            for base in stride(from: prefix, through: bytes.count - 188, by: size) {
                guard bytes[base] == 0x47, bytes[base + 1] & 0x40 != 0, bytes[base + 3] & 0x10 != 0 else { continue }
                let start = base + 4 + (bytes[base + 3] & 0x20 != 0 ? 1 + Int(bytes[base + 4]) : 0)
                guard start + 9 <= base + 188, bytes[start...start + 2].elementsEqual([0, 0, 1]) else { continue }
                let payload = start + 9 + Int(bytes[start + 8])
                if payload + 2 <= base + 188, bytes[payload] == 0xff, bytes[payload + 1] == 0xf2 { return true }
            }
        }
        return false
    }

    static func probe(_ input: URL, resources: URL? = Bundle.main.resourceURL) -> Info? {
        readInfo(input, command: "probe", resources: resources)
    }

    /// Read one CRC-checked frame to select a layout before playback starts.
    static func inspect(_ input: URL, resources: URL? = Bundle.main.resourceURL) -> Info? {
        readInfo(input, command: "inspect", resources: resources)
    }

    private static func readInfo(_ input: URL, command: String, resources: URL?) -> Info? {
        guard let resources else { return nil }
        let process = Process(), pipe = Pipe()
        process.executableURL = executable(in: resources)
        process.arguments = [command, input.path]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return try JSONDecoder().decode(Info.self, from: data)
        } catch { return nil }
    }
}
