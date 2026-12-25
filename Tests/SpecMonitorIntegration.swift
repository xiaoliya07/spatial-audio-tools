import Foundation

@main struct SpecMonitorIntegration {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "SpecMonitorTest", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    static func awaitFinished(_ session: ADMVisualizationSession, timeout: Double = 180) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !session.snapshot(at: 0).finished, Date() < deadline { Thread.sleep(forTimeInterval: 0.025) }
        try require(session.snapshot(at: 0).finished, "Monitor worker timeout")
    }

    static func main() {
        do { try run() }
        catch { FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8)); exit(1) }
    }

    static func report(_ message: String) { FileHandle.standardOutput.write(Data((message + "\n").utf8)) }

    static func run() throws {
        let args = CommandLine.arguments
        guard args.count == 4 || (args.count == 5 && ["--admission-only", "--reserved-trim"].contains(args[4])) else { fatalError("input, resources, independently verified ADM required") }
        let input = URL(fileURLWithPath: args[1]), resources = URL(fileURLWithPath: args[2])
        // Deliberately supply only the new executable: fallback cannot pass.
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("SpecMonitorTest-\(UUID())")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        try FileManager.default.createSymbolicLink(at: work.appendingPathComponent("SpecJOC"),
                                                  withDestinationURL: resources.appendingPathComponent("SpecJOC"))
        try require(ADMVisualizationEngine.allCases.contains(.dolby) && ADMVisualizationEngine.allCases.contains(.openJOC) &&
                    ADMVisualizationEngine.allCases.contains(.cavern), "All three engines remain selectable")
        let strict = ADMVisualizationSession(file: input, renderer: .dolby, resources: work)
        defer { strict.cancel() }
        try awaitFinished(strict)
        try require(strict.snapshot(at: 0).error?.contains("codecdatae") == true && strict.snapshot(at: 0).requiresResearchCompatibility && strict.audio.snapshot.frames == 0 &&
                    strict.snapshot(at: 0).positions.isEmpty, "Strict mode must reject missing codecdatae before publishing PCM")
        let prefix = "Unsupported: EMDF configuration does not meet TS 103 420 Table 56: "
        let suffix = ". Research mode is explicit; production export is refused."
        try require(ADMVisualizationSession.onlyMissingCodecData(prefix + "OAMD: codecdatae must be 1" + suffix), "Single missing field is compatible")
        try require(!ADMVisualizationSession.onlyMissingCodecData(prefix + "JOC: codecdatae must be 1; JOC: groupide must be 1" + suffix),
                    "Other configuration errors cannot offer compatibility retry")
        try require(!ADMVisualizationSession.onlyMissingCodecData("Unsupported: enhanced coupling"), "Other codec features cannot offer compatibility retry")
        report("PASS strict admission, visible compatibility diagnostic, no decoder fallback")
        if args.count == 5 && args[4] == "--admission-only" { return }

        guard let reference = try ADMBWFInput(url: URL(fileURLWithPath: args[3])),
              let format = reference.chunks["fmt "], let data = reference.chunks["data"] else { fatalError("Reference ADM missing") }
        let referenceHeader = try FileHandle(forReadingFrom: reference.url)
        try referenceHeader.seek(toOffset: format.offset)
        let fmt = try referenceHeader.read(upToCount: 16) ?? Data()
        try referenceHeader.close()
        try require(fmt.count == 16, "Reference PCM format missing")
        let stride = UInt64(fmt[12]) | UInt64(fmt[13]) << 8
        try require(stride > 0 && data.size % stride == 0, "Reference PCM sample count invalid")
        let expectedFrames = Int64(data.size / stride)

        let started = Date()
        let session = ADMVisualizationSession(file: input, renderer: .dolby, resources: work, researchCompatibility: true)
        defer { session.cancel() }
        let deadline = Date().addingTimeInterval(180)
        var firstReady: Double?, prefixReady = false
        while !session.snapshot(at: 0).finished, Date() < deadline {
            let snapshot = session.snapshot(at: 0), audio = session.audio.snapshot
            try require(snapshot.error == nil, snapshot.error ?? "")
            if firstReady == nil, snapshot.positions.count == 15, audio.frames > 0 {
                firstReady = Date().timeIntervalSince(started)
            }
            if !snapshot.finished, audio.rate > 0, Double(audio.frames) / audio.rate >= 15 { prefixReady = true }
            Thread.sleep(forTimeInterval: 0.025)
        }
        let final = session.snapshot(at: 0), audio = session.audio.snapshot
        try require(final.finished && final.error == nil, final.error ?? "Full reconstruction timeout")
        try require(firstReady != nil && prefixReady, "Priority PCM/ADM must be available before full completion")
        try require(audio.rate == 48_000 && audio.frames == expectedFrames && audio.channels == 16 && audio.hasLFE,
                    "Full replay must skip prefix PCM without duplicating samples: \(audio.frames)")
        if args.count == 5 && args[4] == "--reserved-trim" {
            try require(final.trimNotice?.contains("warp_mode=3") == true,
                        "Reserved renderer trim must be explicitly disclosed without blocking object PCM")
            report("PASS reserved warp 3 is disclosed as uninterpreted renderer metadata")
        }
        report("PASS 15 objects + LFE, first synchronized content \(String(format: "%.2f", firstReady!))s, full replay \(String(format: "%.2f", Date().timeIntervalSince(started)))s")

        var timeline: ADMObjectTimeline?, checked: Int64 = 0
        var referenceLFEPeak: Float = 0, referenceLFETime = 0.0
        let reader = try FileHandle(forReadingFrom: session.audio.url)
        defer { try? reader.close() }
        try reference.load(cancelled: { false }, commit: { timeline = $0; precondition($1.isEmpty) }, append: { record in
            let pcm = record.dropFirst(16)
            let actual = try reader.read(upToCount: pcm.count) ?? Data()
            try require(actual == pcm, "Stream PCM differs from independently validated BWF at frame \(checked)")
            pcm.withUnsafeBytes { bytes in
                for frame in 0..<(pcm.count / (audio.channels * 4)) {
                    let level = abs(bytes.loadUnaligned(fromByteOffset: (frame * audio.channels + audio.channels - 1) * 4, as: Float.self))
                    if level > referenceLFEPeak {
                        referenceLFEPeak = level; referenceLFETime = Double(checked + Int64(frame)) / audio.rate
                    }
                }
            }
            checked += Int64(pcm.count / (audio.channels * 4))
        })
        try require(checked == audio.frames, "Sample comparison must cover entire stream")
        for time in [0.0, 10, 15, 40, 80, 164] {
            let points = session.snapshot(at: time).positions
            try require(points.count == 15, "Seek metadata at \(time)")
            for (index, track) in timeline!.tracks.enumerated() {
                guard let expected = track.position(at: time) else { fatalError("Reference timeline missing") }
                let actual = points[index]
                try require(actual.id == expected.id && actual.name == expected.name && actual.x == expected.x &&
                            actual.y == expected.y && actual.z == expected.z && actual.ordinal == index + 1,
                            "PCM/sample-clock timeline mismatch at \(time), object \(index + 1)")
            }
        }
        try require(referenceLFEPeak > 0 && session.snapshot(at: referenceLFETime).lfe?.level == referenceLFEPeak,
                    "LFE must match the nonzero reference PCM peak at its actual time")
        report("PASS all \(expectedFrames) samples identical to validated independent ADM; positions/identities at six seek times and actual LFE peak")

        let cancelled = ADMVisualizationSession(file: input, renderer: .dolby, resources: work, researchCompatibility: true)
        cancelled.cancel()
        try awaitFinished(cancelled, timeout: 5)
        try require(cancelled.snapshot(at: 0).positions.isEmpty && cancelled.audio.snapshot.frames == 0 &&
                    cancelled.snapshot(at: 0).error == nil, "Cancelled engine cannot publish stale playback content")
        let invalid = work.appendingPathComponent("invalid.ec3")
        try Data([0, 1, 2, 3]).write(to: invalid)
        let rejected = ADMVisualizationSession(file: invalid, renderer: .dolby, resources: work, researchCompatibility: true)
        defer { rejected.cancel() }
        try awaitFinished(rejected, timeout: 5)
        try require(rejected.snapshot(at: 0).error != nil && rejected.audio.snapshot.frames == 0,
                    "Invalid input must fail explicitly even in compatibility mode")
        report("PASS cancellation and malformed input, no stale content or fallback")
    }
}
