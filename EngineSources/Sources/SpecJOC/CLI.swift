import Foundation

@main struct SpecJOCCommand {
    static func main() {
        do {
            let args = CommandLine.arguments
            if args.count == 5, args[1] == "compressed-range", let start = Double(args[3]), start.isFinite, start >= 0 {
                let input = try SpecEAC3Input(URL(fileURLWithPath: args[2]))
                let target = input.frameIndex(at: start)
                let first = max(0, target - 4)
                try JSONSerialization.data(withJSONObject: ["originFrames": input.sampleOffsets[first], "sampleRate": input.sampleRate,
                                                            "totalFrames": input.sampleCount])
                    .write(to: URL(fileURLWithPath: args[4]), options: .atomic)
                // Pipe compressed syncframes from the indexed preroll boundary;
                // no re-encoding, giant tail-file copies or installed tools.
                for index in first..<input.frames.count { try FileHandle.standardOutput.write(contentsOf: input.accessUnit(index)) }
                return
            }
            if args.count >= 5, args[1] == "monitor" {
                var research = false, start = 0.0, index = 5
                while index < args.count {
                    if args[index] == "--research-allow-missing-codecdata" { research = true; index += 1 }
                    else if args[index] == "--start-seconds", index + 1 < args.count, let value = Double(args[index + 1]), value.isFinite, value >= 0 {
                        start = value; index += 2
                    } else { throw SpecError.invalid("monitor options") }
                }
                guard let priority = Double(args[4]), priority.isFinite, priority > 0 else { throw SpecError.invalid("monitor options") }
                try SpecMonitorStream.run(input: URL(fileURLWithPath: args[2]), directory: URL(fileURLWithPath: args[3]),
                                          prioritySeconds: priority, research: research, startSeconds: start)
                return
            }
            if args.count == 4, args[1] == "decode-pcm" {
                let output = URL(fileURLWithPath: args[3]), reportURL = URL(fileURLWithPath: args[3] + ".report.json")
                guard !FileManager.default.fileExists(atPath: reportURL.path) else { throw SpecError.invalid("PCM report already exists") }
                let result = try EAC3PCMOutput.write(SpecEAC3Input(URL(fileURLWithPath: args[2])), destination: output)
                try SpecOutput.writeNew(JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]), to: reportURL)
                print("Written conventional E-AC-3 PCM: \(output.path)")
                return
            }
            if args.count >= 4, args[1] == "reconstruct" {
                var research = false, compatibilitySidecar = false, index = 4
                while index < args.count {
                    if args[index] == "--research-allow-missing-codecdata" {
                        research = true; index += 1
                    } else if args[index] == "--adm-policy", index + 1 < args.count,
                              args[index + 1] == "strict" || args[index + 1] == "compatibility-sidecar" {
                        compatibilitySidecar = args[index + 1] == "compatibility-sidecar"
                        index += 2
                    } else {
                        throw SpecError.invalid("unknown reconstruction option")
                    }
                }
                let input = URL(fileURLWithPath: args[2]), output = URL(fileURLWithPath: args[3])
                let reportURL = output.appendingPathExtension("report.json")
                guard !FileManager.default.fileExists(atPath: reportURL.path) else { throw SpecError.invalid("report already exists") }
                if compatibilitySidecar {
                    let sidecar = output.deletingPathExtension().appendingPathExtension("oamd-controls.json")
                    guard !FileManager.default.fileExists(atPath: sidecar.path) else { throw SpecError.invalid("renderer-control sidecar already exists") }
                }
                let purpose: SpecADMReconstruction.Purpose = compatibilitySidecar ? .compatibilityADMExport : .admExport
                let report = try SpecADMReconstruction.write(input: SpecEAC3Input(input), destination: output, title: input.deletingPathExtension().lastPathComponent, research: research, purpose: purpose, progress: { done, total in
                    FileHandle.standardError.write(Data("Reconstructing \(done)/\(total) frames\n".utf8))
                    FileHandle.standardError.write(Data("progress=\(Double(done) / Double(max(1, total)) * 95)\n".utf8))
                })
                try SpecOutput.writeNew(JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]), to: reportURL)
                print("Written \(output.path)")
                return
            }
            if args.count == 3, args[1] == "truehd-positions" {
                try writeTrueHDPositions(URL(fileURLWithPath: args[2]))
                return
            }
            if args.count == 4, args[1] == "positions" {
                let recording = try SpecOAMDExtraction.extract(SpecEAC3Input(URL(fileURLWithPath: args[2])))
                let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
                let output = URL(fileURLWithPath: args[3])
                guard !FileManager.default.fileExists(atPath: output.path) else { throw SpecError.invalid("output already exists") }
                try SpecOutput.writeNew(encoder.encode(recording), to: output)
                print("Decoded \(recording.identities.count) OAMD entities, \(recording.sampleCount) samples; positions only, no PCM/ADM output.")
                return
            }
            guard args.count == 3, args[1] == "inspect" else { throw SpecError.unsupported("usage: specjoc inspect <input> | decode-pcm <input> <output.wav> | positions <input> <output.json> | truehd-positions <metadata.txt> | reconstruct <input> <output.wav> [--adm-policy strict|compatibility-sidecar] [--research-allow-missing-codecdata] | monitor <input> <work-directory> <priority-seconds> [--research-allow-missing-codecdata]") }
            let result = try SpecInspector.inspect(URL(fileURLWithPath: args[2]))
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]))
            print("")
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8)); exit(1)
        }
    }

    private struct TrueHDPositionRecord: Encodable {
        let frameSample: Int64
        let identities: [OAMDIdentity]
        let updates: [[OAMDUpdate]]
        let trim: OAMDTrim?
    }

    private static func writeTrueHDPositions(_ input: URL) throws {
        var decoder = OAMDStateDecoder(trimPolicy: .monitorPreserveReservedWarp, carrier: .truehd)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var decoded = false
        for row in try String(contentsOf: input, encoding: .utf8).split(separator: "\n") {
            let fields = row.split(whereSeparator: \.isWhitespace)
            guard fields.count == 3, let frameSample = Int64(fields[0]), let type = UInt32(fields[1]) else {
                throw SpecError.invalid("TrueHD metadata record")
            }
            guard type == 4 else { continue }
            let hex = Array(fields[2].utf8)
            guard hex.count.isMultiple(of: 2), !hex.isEmpty else { throw SpecError.invalid("TrueHD metadata hex payload") }
            var payload = Data(capacity: hex.count / 2)
            for index in stride(from: 0, to: hex.count, by: 2) {
                guard let byte = UInt8(String(decoding: hex[index..<(index + 2)], as: UTF8.self), radix: 16) else {
                    throw SpecError.invalid("TrueHD metadata hex payload")
                }
                payload.append(byte)
            }
            let state = try decoder.decode(OAMDStructure(payload), frameSample: frameSample)
            var line = try encoder.encode(TrueHDPositionRecord(frameSample: frameSample, identities: state.identities,
                                                               updates: state.updates, trim: state.trim))
            line.append(10)
            try FileHandle.standardOutput.write(contentsOf: line)
            decoded = true
        }
        guard decoded else { throw SpecError.unsupported("TrueHD metadata contains no type-4 OAMD records") }
    }

}
