import Foundation
import AppKit
import AVFoundation
import SceneKit
import SwiftUI

@main struct ADMMonitorSmoke {
    static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw NSError(domain: "ADMMonitorSmoke", code: 1,
                                         userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("FAIL \(error)"); exit(1) }
        }
        NSApplication.shared.run()
    }

    @MainActor static func run() async throws {
        let arguments = CommandLine.arguments
        let input = URL(fileURLWithPath: arguments[1])
        let resources = URL(fileURLWithPath: arguments[2])
        let xml = """
        <audioFormatExtended xmlns="urn:test">
          <audioChannelFormat audioChannelFormatID="bed" typeDefinition="DirectSpeakers">
            <audioBlockFormat><position coordinate="X">-1</position><position coordinate="Y">1</position></audioBlockFormat>
          </audioChannelFormat>
          <audioChannelFormat audioChannelFormatID="object" audioChannelFormatName="Moving" typeDefinition="Objects">
            <audioBlockFormat rtime="00:00:00.00000" duration="00:00:01.00000">
              <position coordinate="X">-1</position><position coordinate="Y">1</position><position coordinate="Z">0</position>
            </audioBlockFormat>
            <audioBlockFormat rtime="00:00:01.00000" duration="00:00:01.00000">
              <position coordinate="X">1</position><position coordinate="Y">-1</position><position coordinate="Z">1</position>
              <jumpPosition interpolationLength="0.5">1</jumpPosition>
            </audioBlockFormat>
          </audioChannelFormat>
        </audioFormatExtended>
        """
        let parsed = try ADMObjectTimeline.read(data: Data(xml.utf8))
        try require(parsed.tracks.count == 1, "Static bed must be excluded")
        let point = parsed.tracks[0].position(at: 1.25)!
        try require(abs(point.x) < 0.000001 && abs(point.y) < 0.000001 && point.z == 0.5,
                    "ADM interpolation/coordinate conversion")
        try require(parsed.tracks[0].position(at: 0.1)!.x == -1, "Reverse seek")
        try require(parsed.tracks[0].position(at: 3) == nil, "Expired metadata must not remain visible")
        do {
            _ = try ADMObjectTimeline.read(data: Data(xml.replacingOccurrences(of: "duration=\"00:00:01.00000\"", with: "duration=\"invalid\"").utf8))
            try require(false, "Invalid timestamps must be rejected")
        } catch is CocoaError { }
        catch let error as NSError where error.domain == "ADM" { }

        let scene = SpeakerRoomSceneCanvas(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let fullLayout = SpeakerMonitorLayout()
        scene.updateSpeakers(fullLayout, visible: false)
        let root = scene.scene!.rootNode
        for speaker in fullLayout.visibleSpeakers {
            try require(root.childNode(withName: speaker.name, recursively: false)?.isHidden == true,
                        "Decode monitor must hide fixed speaker \(speaker.name)")
        }
        scene.updateObjects([ADMObjectPosition(id: "coordinate", name: "Coordinate", x: -1, y: 1, z: 1)])
        let object = root.childNode(withName: "Coordinate", recursively: false)!
        try require(object.simdPosition == SIMD3<Float>(-2, 2.5, -2), "ADM axes must map to the defined monitor coordinates")
        let marker = object.childNode(withName: "ADMObjectSphere", recursively: false)!
        let sphere = marker.geometry as! SCNSphere
        try require(sphere.radius > 0.1 && sphere.segmentCount >= 32 && sphere.firstMaterial?.lightingModel == .blinn,
                    "Objects must be larger, shaded 3D sphere meshes")
        try require(sphere.firstMaterial?.readsFromDepthBuffer == false,
                    "Room reference lines must not draw across the object surface")
        let center = object.simdPosition + marker.simdPosition
        let radius = Float(sphere.radius)
        try require(center.x - radius > -2 && center.y + radius < 2.5 && center.z - radius > -2,
                    "Visual spheres must fit inside the room without changing metadata coordinates")
        scene.updateObjects([ADMObjectPosition(id: "coordinate", name: "Coordinate", x: 1, y: -1, z: 0)])
        try require(root.childNode(withName: "Coordinate", recursively: false) === object && object.simdPosition == SIMD3<Float>(2, 0, 2),
                    "Motion must reuse scene nodes and preserve handedness")
        scene.updateObjects([])
        try require(root.childNode(withName: "Coordinate", recursively: false) == nil, "Removed objects must leave the scene")
        scene.updateSpeakers(fullLayout)
        try require(root.childNode(withName: "L", recursively: false)?.isHidden == false,
                    "Layout guide must retain fixed speaker balls")
        var framePositions = [ADMObjectPosition(id: "frame", name: "Frame", x: 0, y: 0, z: 0.5)]
        scene.objectFrameProvider = { framePositions }
        scene.displayFrame(at: 0)
        let frameObject = root.childNode(withName: "Frame", recursively: false)!
        framePositions = [ADMObjectPosition(id: "frame", name: "Frame", x: 0.5, y: 0.5, z: 0.75)]
        scene.displayFrame(at: 1)
        try require(frameObject.simdPosition == SIMD3<Float>(1, 1.875, -1), "Each display frame must read the current PCM-clock provider")
        let frozenFrame = frameObject.simdPosition
        scene.displayFrame(at: 100)
        try require(frameObject.simdPosition == frozenFrame, "Display time must never advance object metadata independently")
        scene.objectFrameProvider = nil
        scene.updateObjects([])
        print("PASS scene: separate object/speaker modes, coordinate axes, stable nodes, removal")

        for renderer in ADMVisualizationEngine.allCases {
            let session = ADMVisualizationSession(file: input, renderer: renderer, resources: resources)
            defer { session.cancel() }
            let deadline = Date().addingTimeInterval(60)
            var snapshot = session.snapshot(at: 0.2)
            while !snapshot.finished, snapshot.error == nil, Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
                snapshot = session.snapshot(at: 0.2)
            }
            try require(snapshot.error == nil, "\(renderer): \(snapshot.error ?? "")")
            print("\(renderer) finished=\(snapshot.finished) count=\(snapshot.objectCount) visible=\(snapshot.positions.count) until=\(snapshot.availableUntil)")
            try require(snapshot.finished && snapshot.objectCount == 15 && snapshot.positions.count == 15,
                        "\(renderer): real JOC must contain 15 dynamic objects, not static speaker balls")
            let later = session.snapshot(at: min(4, snapshot.availableUntil - 0.1))
            try require(later.positions.count == 15 && later.positions != snapshot.positions,
                        "\(renderer): objects must follow file movement")
            if arguments.count > 4 {
                let directory = URL(fileURLWithPath: arguments[4], isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                scene.updateSpeakers(fullLayout, visible: false)
                scene.updateObjects(later.positions)
                scene.updateCamera()
                for (name, scheme) in [("light", ColorScheme.light), ("dark", .dark)] {
                    scene.updateSurfaceColor(for: scheme)
                    let bitmap = NSBitmapImageRep(data: scene.snapshot().tiffRepresentation!)!
                    try bitmap.representation(using: .png, properties: [:])!.write(to:
                        directory.appendingPathComponent("\(renderer.rawValue)-\(name).png"))
                }
            }
            let repeated = session.snapshot(at: 0.2)
            try require(repeated.positions == snapshot.positions, "\(renderer): metadata must not run on wall time")
            try require(session.snapshot(at: snapshot.availableUntil + 1).positions.isEmpty,
                        "\(renderer): no fabricated positions past available metadata")
            print("PASS \(renderer): \(snapshot.objectCount) real ADM objects, \(snapshot.availableUntil)s timeline, reversible seek")
        }

        let player = PlaybackModel()
        try require(player.objectRenderer == .openJOC, "Default object engine must be OpenJOC")
        player.volume = 0
        player.files = [input]
        player.select(input)
        let deadline = Date().addingTimeInterval(30)
        while (player.elapsed < 0.3 || player.objectPositions.isEmpty), Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(player.playing && player.elapsed >= 0.3, "Existing PCM playback must run independently")
        try require(player.objectPositions.count == 15, "Monitor must display parsed objects during PCM playback")
        player.pause()
        try await Task.sleep(for: .milliseconds(100))
        let frozen = player.objectPositions, frozenTime = player.elapsed
        try await Task.sleep(for: .milliseconds(250))
        try require(player.objectPositions == frozen && player.elapsed == frozenTime, "Pause must freeze both PCM clock and objects")
        try require(player.objectMonitor.frameProvider?() == frozen, "Visible frame provider must use the same paused PCM clock")
        player.seek(to: 1.5)
        try await Task.sleep(for: .milliseconds(300))
        try require(abs(player.elapsed - 1.5) < 0.1 && player.paused && !player.objectPositions.isEmpty,
                    "Paused seek must select matching ADM time")
        player.objectRenderer = .cavern
        while player.objectPositions.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        try require(player.paused && abs(player.elapsed - 1.5) < 0.1 && player.objectPositions.count == 15,
                    "Changing ADM engine must preserve PCM transport")
        player.clearPlaylist()
        try require(player.objectPositions.isEmpty && !player.playing, "Queue removal clears object scene and PCM")
        try require(player.objectMonitor.frameProvider == nil && !player.objectMonitor.isPlaying,
                    "Queue removal must release the native frame provider")
        print("PASS PCM playback + ADM monitor: independent audio, pause, seek, engine switch, queue clear")

        // A WAV is valid PCM but is rejected by OpenJOC's compressed ADM gate.
        // That independent failure must not silence or stop normal playback.
        let wave = URL(fileURLWithPath: arguments[3])
        player.decoder = .cavernRenderer
        player.objectRenderer = .openJOC
        player.files = [wave]
        player.select(wave)
        let failureDeadline = Date().addingTimeInterval(15)
        while (player.elapsed < 0.4 || !player.objectStatus.contains("无法解析")), Date() < failureDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(player.playing && player.elapsed >= 0.4 && player.objectPositions.isEmpty && player.objectStatus.contains("无法解析"),
                    "ADM rejection must remain independent of valid PCM playback: \(player.status) / \(player.objectStatus)")
        player.clearPlaylist()
        print("PASS rejected ADM input: explicit error, empty scene, PCM playback unaffected")

        let state = PlaybackPCM(names: ["L", "R"])
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 128)!
        buffer.frameLength = 128
        state.render(128, UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList))
        try require(state.frames == 0, "Buffering must not advance the object sample clock")
        try require(state.push(Array(repeating: 0, count: 256)), "PCM fixture")
        state.render(128, UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList))
        try require(state.frames == 128, "Clock must count consumed PCM samples")
        state.render(128, UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList))
        try require(state.frames == 128, "Underflow must freeze the sample clock")
        print("PASS consumed-sample clock: buffering and underflow freeze visualization time")
    }
}
