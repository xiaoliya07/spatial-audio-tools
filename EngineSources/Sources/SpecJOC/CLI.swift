import Foundation

@main struct SpecJOCCommand {
    static func main() {
        do {
            let args = CommandLine.arguments
            if (args.count == 5 || args.count == 6), args[1] == "monitor" {
                let research = args.count == 6 && args[5] == "--research-allow-missing-codecdata"
                guard let priority = Double(args[4]), priority.isFinite, priority > 0,
                      args.count == 5 || research else { throw SpecError.invalid("monitor options") }
                try SpecMonitorStream.run(input: URL(fileURLWithPath: args[2]), directory: URL(fileURLWithPath: args[3]),
                                          prioritySeconds: priority, research: research)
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
            if (args.count == 4 || args.count == 5), args[1] == "reconstruct" {
                let research = args.count == 5 && args[4] == "--research-allow-missing-codecdata"
                guard args.count == 4 || research else { throw SpecError.invalid("unknown reconstruction option") }
                let input = URL(fileURLWithPath: args[2]), output = URL(fileURLWithPath: args[3])
                let reportURL = output.appendingPathExtension("report.json")
                guard !FileManager.default.fileExists(atPath: reportURL.path) else { throw SpecError.invalid("report already exists") }
                let report = try SpecADMReconstruction.write(input: SpecEAC3Input(input), destination: output, title: input.deletingPathExtension().lastPathComponent, research: research, progress: { done, total in
                    FileHandle.standardError.write(Data("Reconstructing \(done)/\(total) frames\n".utf8))
                })
                try SpecOutput.writeNew(JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]), to: reportURL)
                print("Written \(output.path)")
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
            guard args.count == 3, args[1] == "inspect" else { throw SpecError.unsupported("usage: specjoc inspect <input> | decode-pcm <input> <output.wav> | positions <input> <output.json> | reconstruct <input> <output.wav> [--research-allow-missing-codecdata] | monitor <input> <work-directory> <priority-seconds> [--research-allow-missing-codecdata]") }
            let result = try SpecInspector.inspect(URL(fileURLWithPath: args[2]))
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]))
            print("")
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8)); exit(1)
        }
    }
}
