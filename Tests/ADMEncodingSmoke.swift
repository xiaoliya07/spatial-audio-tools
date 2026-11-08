import Foundation

/// Compile with ADMEncodingEngine.swift and ADMEncodingFormat.swift.
@main
struct ADMEncodingSmoke {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 4 else {
            fatalError("usage: ADMEncodingSmoke <ADMEncoder resources> <ADM master> <7.1.4 WAV>")
        }
        let resources = URL(fileURLWithPath: args[1])
        let adm = URL(fileURLWithPath: args[2])
        let bed = URL(fileURLWithPath: args[3])
        let admFormat = try ADMEncodingEngine.inputFormat(adm, format: .ddpJOC)
        precondition(admFormat == "atmos_mezz")
        let bedFormat = try ADMEncodingEngine.inputFormat(bed, format: .ddpJOC)
        precondition(bedFormat == "cbi_wav")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ADMEncodingSmoke-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let worker = ADMEncodingEngine(resources: resources)
        defer { worker.finish() }
        let output = folder.appendingPathComponent("master.ec3")
        let sentinel = Data("existing file must survive failure".utf8)
        try sentinel.write(to: output)
        // A rejected TrueHD Atmos input must leave the existing destination intact.
        do {
            _ = try worker.encode(.init(input: bed, output: output, format: .trueHDAtmos, rate: 0, drc: "none"), log: { _ in })
            fatalError("plain WAV was accepted as an ADM master")
        } catch {
            let preserved = try Data(contentsOf: output)
            precondition(preserved == sentinel)
        }
        let summary = try worker.encode(.init(input: adm, output: output, format: .ddpJOC, rate: 768, drc: "music_light"), log: { FileHandle.standardOutput.write(Data($0.utf8)) })
        let encoded = try Data(contentsOf: output)
        precondition(encoded != sentinel)
        print(summary)
        // Exercise the bed path and atomic replacement again.
        print(try worker.encode(.init(input: bed, output: output, format: .ddpJOC, rate: 448, drc: "film_light"), log: { _ in }))
        let media = adm.deletingLastPathComponent()
        let cases: [(ADMEncodingFormat, String)] = [
            (.dd, "stereo.wav"), (.ddp, "surround_51.wav"),
            (.ddpBluRay, "surround_71.wav"), (.trueHD, "surround_71.wav"),
            (.trueHDAtmos, adm.lastPathComponent), (.ac4ims, adm.lastPathComponent)
        ]
        for (format, file) in cases {
            let destination = folder.appendingPathComponent(format.rawValue).appendingPathExtension(format.fileExtension)
            let summary = try worker.encode(.init(input: media.appendingPathComponent(file), output: destination,
                format: format, rate: format.defaultDataRate, drc: "film_light"), log: { _ in })
            print("\(format.displayName): \(summary)")
        }
        let cancelled = ADMEncodingEngine(resources: resources)
        cancelled.cancel()
        do {
            _ = try cancelled.encode(.init(input: adm, output: output, format: .ddpJOC, rate: 768, drc: "none"), log: { _ in })
            fatalError("cancelled worker started encoding")
        } catch is CancellationError { }
        cancelled.finish()
        let active = ADMEncodingEngine(resources: resources)
        defer { active.finish() }
        let beforeCancel = try Data(contentsOf: output)
        do {
            _ = try active.encode(.init(input: adm, output: output, format: .ddpJOC, rate: 768, drc: "none"), log: { text in
                if text.contains("Input -> Output") { active.cancel() }
            })
            fatalError("running encode ignored cancellation")
        } catch is CancellationError { }
        let afterCancel = try Data(contentsOf: output)
        precondition(beforeCancel == afterCancel)
        print("PASS: ADM and bed encoding, format validation, atomic replacement, all seven formats, failure preservation, preflight and running cancellation")
    }
}
