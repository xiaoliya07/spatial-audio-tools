import Foundation

/// A bounded prefix audit, deliberately separate from full-song/DSP checks.
/// Uses only the independent parser/decoder, never an external fallback.
@main enum SpecDecoderCorpusAudit {
    private static func hasJOCCarrier(_ input: SpecEAC3Input) throws -> Bool {
        var pcm = EAC3PCMDecoder()
        for index in input.frames.indices {
            let raw = input.frame(index)
            let audio = try pcm.metadata(raw)
            do {
                _ = try EMDF.objectCarrier(in: raw, skips: audio.skips).objectPair()
                return true
            } catch let error as SpecError {
                if case .invalid(let message) = error,
                   message == "expected one paired JOC/OAMD EMDF in audio-block skip fields, found 0" {
                    continue
                }
                throw error
            }
        }
        return false
    }

    static func main() throws {
        guard (3...4).contains(CommandLine.arguments.count) else { throw SpecError.invalid("usage: audit music-directory report.json [frame-limit; 0=all]") }
        guard let limit = Int(CommandLine.arguments.count == 4 ? CommandLine.arguments[3] : "32"), limit >= 0 else {
            throw SpecError.invalid("frame limit must be nonnegative")
        }
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])!
        let urls = enumerator.compactMap { $0 as? URL }.filter {
            ["m4a","mp4","ec3","eac3"].contains($0.pathExtension.lowercased()) && !$0.lastPathComponent.contains("animated_artwork")
        }.sorted { $0.path < $1.path }
        var rows: [[String: Any]] = [], totals: [String: Int] = [:], decoded = 0, synthesized = 0
        for (number, url) in urls.enumerated() {
            var stage = "container", frames = 0
            var row: [String: Any] = ["path": url.resolvingSymlinksInPath().path]
            do {
                let input = try SpecEAC3Input(url)
                row["indexed_frames"] = input.frames.count
                stage = "joc_detection"
                if try hasJOCCarrier(input) {
                    var pcm = EAC3PCMDecoder(), oamd = OAMDStateDecoder(trimPolicy: .monitorPreserveReservedWarp)
                    var interpolation = JOCInterpolation()
                    var objectDecoder = JOCPCMDecoder()
                    var sample: Int64 = 0
                    for index in input.frames.prefix(limit == 0 ? input.frames.count : limit).indices {
                        let raw = input.frame(index)
                        stage = "pcm_syntax_crc"
                        let audio = index < 2 ? try pcm.decode(raw) : try pcm.metadata(raw)
                        stage = "emdf"
                        let pair = try EMDF.objectCarrier(in: raw, skips: audio.skips).objectPair()
                        stage = "joc_coefficients"
                        let coefficients = try JOCCoefficients(pair.joc.data)
                        _ = try interpolation.coefficients(coefficients)
                        stage = "oamd_state"
                        let metadata = try oamd.decode(OAMDStructure(pair.oamd.data), frameSample: sample)
                        if index < 2 {
                            stage = "object_pcm"
                            let objects = try objectDecoder.decode(pcm: audio, coefficients: coefficients, metadata: metadata)
                            guard objects.allSatisfy({ $0.count == 1536 && $0.allSatisfy(\.isFinite) }) else {
                                throw SpecError.invalid("nonfinite or incomplete object PCM")
                            }
                            synthesized += 1
                        }
                        sample += Int64(try EAC3Frame(raw).samples)
                        frames += 1
                    }
                    row["status"] = limit == 0 ? "passed_full" : "passed_prefix"
                } else {
                    row["status"] = "non_joc_eac3"
                }
            } catch let error as SpecError {
                if case .unsupported(let message) = error, stage == "container", message == "requires exactly one E-AC-3 track" {
                    row["status"] = "non_eac3_or_ambiguous_tracks"
                } else {
                    if case .unsupported = error { row["status"] = "unsupported" }
                    else { row["status"] = "failed" }
                    row["stage"] = stage; row["error"] = error.description
                }
            } catch { row["status"] = "failed"; row["stage"] = stage; row["error"] = String(describing: error) }
            row["audited_frames"] = frames; decoded += frames
            totals[row["status"] as! String, default: 0] += 1
            rows.append(row)
            if (number + 1) % 100 == 0 { print("progress \(number + 1)/\(urls.count) \(totals)"); fflush(stdout) }
        }
        let report: [String: Any] = ["scope": "whole-file container/index; contiguous PCM syntax/CRC, EMDF, JOC coefficients/interpolation, OAMD; first two frames also synthesize object PCM", "frame_limit": limit, "files": rows, "totals": totals, "audited_frames": decoded, "synthesized_frames": synthesized]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted,.sortedKeys]).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
        print("CORPUS \(totals) frames=\(decoded)")
        guard totals["failed", default: 0] == 0 else { throw SpecError.invalid("corpus audit found parser failures; see report") }
    }
}
