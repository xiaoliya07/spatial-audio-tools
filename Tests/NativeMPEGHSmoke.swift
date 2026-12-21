import AppKit
import AVFoundation
import Foundation

@main struct NativeMPEGHSmoke {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); print("PASS native MPEG-H app"); exit(0) }
            catch { print("FAIL", error); exit(1) }
        }
        NSApplication.shared.run()
    }
    static func check(_ ok: Bool, _ message: String) throws {
        if !ok { throw NSError(domain: "NativeMPEGH", code: 1, userInfo: [NSLocalizedDescriptionKey:message]) }
    }
    @MainActor static func wait(_ line: Int = #line, until condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(60)
        while !condition() {
            try check(Date() < end, "Timeout at line \(line)")
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    @MainActor static func run() async throws {
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let destination = URL(fileURLWithPath: CommandLine.arguments[2])
        let layout = RASpeakerLayout.all.first { $0.cicp == 6 }!
        let model = RADecoderModel()
        try check(model.mpegHEngine == .mpegh3ddc, "export default")
        try check(MPEGHEngine.menuOptions(showingOtherDecoders: false).map { $0.title } == ["MPEG-H 3D"], "standard menu")
        try check(MPEGHEngine.menuOptions(showingOtherDecoders: true) == [.mpegh3ddc, .libmpegh], "extended menu")
        model.exportLocation = .custom
        model.customFolder = destination
        model.speakerLayout = layout
        model.exportLayouts = [.multichannel,.objects]
        model.jobs = [RAAudioJob(inputURL: input)]
        model.startBatch()
        try await wait { !model.isProcessing }
        try check(model.completedCount == 1, model.jobs.first?.detail ?? model.scanMessage ?? "export")
        let folder = model.jobs[0].outputURLs.first { $0.pathExtension != "wav" }!
        let csv = try String(contentsOf: folder.appendingPathComponent("Object_Trajectories.csv"), encoding: .utf8)
        try check(csv.hasPrefix("MPEGH-OAM,2,48000,1\n"), "bad timeline")
        let stem = try AVAudioFile(forReading: folder.appendingPathComponent("Object_01.wav"))
        try check(stem.length == 469*1024 && stem.processingFormat.channelCount == 1, "bad stem")
        print("PASS native object WAV + OAM and multichannel export")
        let session = PlaybackDecodeSession(file: input, decoder: .dolbyReferencePlayer,
            layout: layout.playbackLayout, duration: 0, resources: Bundle.main.resourceURL!,
            mpegHLayout: layout)
        defer { session.cancel() }
        session.requestPlayback(until: .infinity)
        try await wait { session.snapshot.finished }
        try check(session.snapshot.error == nil, session.snapshot.error ?? "stream")
        let samples = try Data(contentsOf: session.pcmURL).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        try check(samples.count == 469*1024*6 && samples.contains { abs($0)>0.001 }, "missing audio")
        var muted = Array(samples[(4091*6)..<(12000*6)])
        var solo = muted
        try session.applyObjectControls(&muted, at: 4091, muted:["mpegH.1"], solo:[])
        try session.applyObjectControls(&solo, at: 4091, muted:[], solo:["mpegH.1"])
        try check(muted.allSatisfy { abs($0)<1e-6 }, "mute leakage")
        try check(zip(solo,samples.dropFirst(4091*6)).allSatisfy { abs($0-$1)<1e-6 }, "solo mismatch")
        let sample = destination.appendingPathComponent("geometry.csv")
        try "BED,0\nMPEGH-OAM,3,48000,2\n0,1,30,30,1,1,1,0,0,0,0.4\n0,2,-90,-30,1,1,1,0,0,0,0.5\n48000,1,-30,30,1,1,1,0,0,0,0.4\n".write(to:sample,atomically:true,encoding:.utf8)
        let timeline = MPEGHObjectTimeline(url:sample)
        let points = timeline.positions(at:0)
        for time in [0.25, 0.5, 0.75, 1.0] {
            let frame = timeline.positions(at: time)
            try check(frame.map { $0.id } == ["mpegH.1", "mpegH.2"], "duplicate or missing object")
            try check(abs(frame[0].x - (2 * time - 1) * sqrt(3) / 4) < 1e-6, "motion interpolation")
        }
        try check(points.count==2 && abs(points[0].x+sqrt(3)/4)<1e-6 && abs(points[0].y-0.75)<1e-6 && points[1].x>0, "azimuth")
        let sphere = RASphericalGeometry.position(points[0])
        try check(abs(sphere.y-0.98)<1e-5 && sphere.x<0 && sphere.z<0, "sphere")
        try check(abs(RASpeakerMatrix.objectRoomPosition(points[1]).z-0.25)<1e-6, "lower layer")
        print("PASS PCM, seek offsets, M/S, signed sphere and room coordinates")
        if CommandLine.arguments.count > 3 {
            let music = URL(fileURLWithPath: CommandLine.arguments[3])
            let target = RASpeakerLayout.standard22Point2
            let multi = PlaybackDecodeSession(file: music, decoder: .dolbyReferencePlayer,
                layout: target.playbackLayout, duration: 0, resources: Bundle.main.resourceURL!,
                mpegHLayout: target, mpegHEngine: .mpegh3ddc)
            defer { multi.cancel() }
            multi.requestPlayback(until: 3)
            try await wait { multi.snapshot.frames > 96000 || multi.snapshot.finished }
            try check(multi.snapshot.frames > 96000, multi.snapshot.error ?? "short music")
            let actual = multi.mpegHObjectTimeline!.positions(at: 1.25)
            try check(actual.count == 24 && abs(actual[0].x+0.5)<1e-6 && abs(actual[1].x-0.5)<1e-6, "music positions")
            let data = try Data(contentsOf: multi.pcmURL)
            let chunk = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)[(30103*24)..<(95107*24)]) }
            var one = chunk, rest = chunk, silent = chunk, right = chunk
            try multi.applyObjectControls(&one, at:30103, muted:[], solo:["mpegH.12"])
            try multi.applyObjectControls(&rest, at:30103, muted:["mpegH.12"], solo:[])
            try multi.applyObjectControls(&silent, at:30103, muted:[], solo:["mpegH.9","mpegH.10"])
            try multi.applyObjectControls(&right, at:30103, muted:[], solo:["mpegH.2"])
            try check(right.contains { abs($0)>1e-7 }, "missing FR")
            try check(silent.allSatisfy { $0 == 0 }, "silent objects leaked")
            try check(one.contains { abs($0)>1e-7 } && rest.contains { abs($0)>1e-7 }, "missing music")
            for i in chunk.indices {
                if i%24 != 1 { try check(abs(right[i]) < 1e-7, "22.2 FR routing") }
                try check(abs(chunk[i]-one[i]-rest[i]) < 1e-6, "mixed object leakage")
            }
            print("PASS 24-object music, 22.2 FR, silent pair and complementary solo/mute")
        }
        let player = PlaybackModel()
        player.volume = 0
        player.files = [input]
        player.mpegHLayout = layout
        try check(player.mpegHEngine == .mpegh3ddc, "player default")
        defer { player.stop(); player.cancelDecodedSessions() }
        player.select(input)
        try await wait { player.elapsed > 0.15 && !player.objectMonitor.positions.isEmpty }
        try check(player.trackPages.contains(.object), "missing object page")
        player.objectMonitor.setObject("mpegH.1", soloMode:false, enabled:true)
        try await wait { player.elapsed>0.4 && player.levels.allSatisfy { $0<0.0001 } }
        try check(player.mpegHObjectPositions().first?.visibility == 0, "mute not reflected in monitor")
        player.objectMonitor.setObject("mpegH.1", soloMode:true, enabled:true)
        try await wait { player.levels.contains { $0>0.001 } }
        player.pause()
        player.mpegHEngine = .libmpegh
        try await wait { player.paused && !player.isDecoding }
        try check(player.objectMonitor.solo.isEmpty,"engine state leaked")
        player.mpegHEngine = .mpegh3ddc
        try await wait { player.paused && !player.isDecoding }
        player.pause()
        try await wait { player.levels.contains { $0>0.001 } }
        print("PASS live player controls and engine switching")
    }
}
