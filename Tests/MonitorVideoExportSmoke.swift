import AppKit
import AVFoundation
import SceneKit
import SwiftUI
import CoreImage

@MainActor private final class MonitorExportFixtureState: ObservableObject {
    let reference = MonitorCanvasReference()
    @Published var showsSheet = false
    @Published var revision = 0
}

private struct MonitorExportFixture: View {
    @ObservedObject var state: MonitorExportFixtureState
    let sheet: MonitorVideoExportView

    var body: some View {
        SpeakerRoomSceneView(yaw: SpeakerMonitorViewpoint.angleYaw, pitch: SpeakerMonitorViewpoint.anglePitch,
            zoom: 1, speakers: SpeakerMonitorLayout(), highlightedSpeaker: nil, showsSpeakers: false,
            monitorStyle: .dolbyAtmosRenderer, showsObjectNumbers: true,
            onRotate: { _, _ in }, onInteractionBegan: {},
            onCanvasReady: { state.reference.canvas = $0 })
            .id(state.revision)
            .sheet(isPresented: $state.showsSheet) { sheet }
    }
}

@main struct MonitorVideoExportSmoke {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "MonitorVideoExportSmoke", code: 1,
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
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let resources = URL(fileURLWithPath: CommandLine.arguments[2])
        let output = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        if ProcessInfo.processInfo.environment["SPATIAL_EXPORT_STYLE_ONLY"] == "1" {
            try await checkStyleParity(output: output)
            return
        }
        if ProcessInfo.processInfo.environment["SPATIAL_EXPORT_SESSION_CACHE_ONLY"] == "1" {
            try await checkCancelledSessionCacheReuse(source: source, resources: resources)
            return
        }
        let player = PlaybackModel(resources: resources)
        player.objectRenderer = .dolby
        player.volume = 0
        player.files = [source]
        player.select(source)
        defer { player.stop(); player.cancelDecodedSessions(); player.cancelObjectSessions() }
        let deadline = Date().addingTimeInterval(90)
        while (player.objectPositions.isEmpty || player.isDecoding), Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(!player.objectPositions.isEmpty, "Real source must decode objects: \(player.status)")
        if !player.paused { player.pause() }
        let signalError = ADMVisualizationSession.decoderFailure(engine: "Dolby JOC", status: 9, signalled: true,
            diagnostics: "metadata_seconds=11.5\nmonitor_trim_notice=布局 trim / warp 已保留\n",
            logURL: output.appendingPathComponent("engine.log"))
        try require(signalError.contains("信号 9") && !signalError.contains("trim") && !signalError.contains("metadata_seconds"),
                    "Signal failure must disclose the exit reason without treating progress/trim notices as errors")
        // The paused maintenance timer requests ~20 seconds every 250 ms.
        // Export must still decode beyond that watermark and return real PCM.
        try player.beginMonitorExportDecode(duration: 32)
        _ = try await player.monitorExportFrames(startFrame: 0, count: 960, duration: 32, fps: 30)
        player.endMonitorExport()
        print("PASS paused export decoded 32 seconds across playback lookahead; signal diagnostics distinguish trim notices")

        let interruptedSession = ADMVisualizationSession(file: source, renderer: .dolby, resources: resources,
                                                         researchCompatibility: true)
        defer { interruptedSession.cancel() }
        let interruptedDeadline = Date().addingTimeInterval(30)
        while interruptedSession.snapshot(at: 0).positions.isEmpty && Date() < interruptedDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        let processList = Process()
        let processPipe = Pipe()
        processList.executableURL = URL(fileURLWithPath: "/bin/ps")
        processList.arguments = ["-axo", "pid=,command="]
        processList.standardOutput = processPipe
        try processList.run()
        let processData = processPipe.fileHandleForReading.readDataToEndOfFile()
        processList.waitUntilExit()
        let workPath = interruptedSession.audio.url.deletingLastPathComponent().path
        let decoderLine = String(decoding: processData, as: UTF8.self).components(separatedBy: .newlines)
            .first { $0.contains(workPath) && $0.contains("specjoc monitor") }
        guard let pidText = decoderLine?.split(separator: " ").first, let pid = Int32(pidText) else {
            throw NSError(domain: "MonitorVideoExportSmoke", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Cannot identify fixture decoder process"])
        }
        try require(kill(pid, SIGKILL) == 0, "Interrupt only fixture decoder")
        while !interruptedSession.snapshot(at: 0).finished && Date() < interruptedDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        let interruptedError = interruptedSession.snapshot(at: 0).error ?? ""
        try require(interruptedSession.wasInterrupted && interruptedError.contains("信号 9") &&
                    !interruptedError.contains("metadata_seconds=") && !interruptedError.contains("monitor_trim_notice="),
                    "Real signal termination must preserve the actual failure cause")
        print("PASS real decoder SIGKILL reported signal 9 without misidentifying progress or trim notices")

        let state = MonitorExportFixtureState()
        // Construct the same export sheet before makeNSView registers a canvas.
        let sheet = MonitorVideoExportView(player: player, canvasReference: state.reference,
                                           queue: MonitorVideoExportQueue.shared)
        try require(state.reference.canvas == nil, "Fixture must begin without a canvas")
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 640, height: 360),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MonitorExportFixture(state: state, sheet: sheet))
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        var canvas = try sheet.canvasReference.resolve()
        let firstCanvasID = ObjectIdentifier(canvas)
        // Recreate and resize the native monitor after the sheet value exists.
        state.revision += 1
        window.setContentSize(NSSize(width: 800, height: 450))
        try await Task.sleep(for: .milliseconds(300))
        canvas = try sheet.canvasReference.resolve()
        try require(ObjectIdentifier(canvas) != firstCanvasID, "Export must resolve the replacement canvas")
        state.showsSheet = true
        try await Task.sleep(for: .milliseconds(400))
        try require(window.attachedSheet != nil, "Real SwiftUI export sheet must be presented")
        try require(try sheet.canvasReference.resolve() === canvas, "Opening the sheet must retain the current canvas")
        print("PASS SwiftUI canvas handoff: sheet constructed before canvas, native view replaced, window resized, export sheet opened")
        let testStyle: ObjectMonitorStyle
        switch ProcessInfo.processInfo.environment["SPATIAL_EXPORT_TEST_STYLE"] {
        case "logic": testStyle = .logicPro
        case "person": testStyle = .dolbyReferencePlayerPerson
        default: testStyle = .dolbyAtmosRenderer
        }
        let testScheme: ColorScheme = ProcessInfo.processInfo.environment["SPATIAL_EXPORT_TEST_APPEARANCE"] == "light" ? .light : .dark
        canvas.updateMonitorStyle(testStyle)
        canvas.updateSurfaceColor(for: testScheme)
        canvas.synchronizeOrbit(yaw: SpeakerMonitorViewpoint.anglePreset(for: testStyle).yaw,
            pitch: SpeakerMonitorViewpoint.anglePreset(for: testStyle).pitch, zoom: 1, animating: false)
        canvas.updateSpeakers(SpeakerMonitorLayout(), visible: false)
        canvas.showsObjectNumbers = true
        canvas.updateCamera()
        canvas.updateObjects([])
        let imageContext = CIContext(options: [.workingColorSpace: NSNull()])
        func image(_ buffer: CVPixelBuffer) -> CGImage {
            imageContext.createCGImage(CIImage(cvPixelBuffer: buffer),
                                       from: CGRect(x: 0, y: 0, width: 640, height: 360))!
        }
        let emptyPixels = NSBitmapImageRep(cgImage: image(canvas.captureExportFrame(pixelBufferPool: nil, width: 640, height: 360)!))
        // Simulate a live provider which would clear the manually rendered frame.
        canvas.objectFrameProvider = { [] }
        canvas.updateObjectSeek(revision: 1, preparing: true)
        canvas.beginExportPresentation()
        canvas.objectsAnimating = true
        let presentationOrigin = CACurrentMediaTime()
        defer { canvas.endExportPresentation(); player.endMonitorExport() }
        try player.beginMonitorExportDecode(duration: 3)
        let frames = try await player.monitorExportFrames(startFrame: 0, count: 90, duration: 3, fps: 30)
        let activeFrames = frames.filter { $0.contains { ($0.visibility ?? 0) > 0.1 } }
        try require(!activeFrames.isEmpty, "Export must advance signal visibility while playback is paused")
        let movie = output.appendingPathComponent("monitor.mp4")
        try? FileManager.default.removeItem(at: movie)
        let writer = try AVAssetWriter(outputURL: movie, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360
        ])
        writer.add(input)
        try require(writer.startWriting(), "Video writer must start")
        writer.startSession(atSourceTime: .zero)
        var expectedImage: CGImage?
        var chosenFrame = 0
        var maximumVisible = 0
        var maximumVisibility = 0.0
        var references: [Int: CGImage] = [:]
        for (index, objects) in frames.enumerated() {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            canvas.updateObjects(objects, at: presentationOrigin + Double(index) / 30)
            canvas.displayFrame(at: CACurrentMediaTime())
            SCNTransaction.flush()
            let visible = canvas.scene!.rootNode.childNodes.reduce(0) { count, node in
                guard let marker = node.childNode(withName: "ADMObjectSphere", recursively: false) else { return count }
                return count + (marker.isHidden || marker.opacity <= 0.1 ? 0 : 1)
            }
            let buffer = canvas.captureExportFrame(pixelBufferPool: adaptor.pixelBufferPool, width: 640, height: 360)!
            if [59, 60, 89].contains(index) { references[index] = image(buffer) }
            try require(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: 30)), "Append frame")
            maximumVisible = max(maximumVisible, visible)
            let visibility = objects.reduce(0.0) { $0 + Double($1.visibility ?? 0) }
            if visibility > maximumVisibility {
                maximumVisibility = visibility
                chosenFrame = index
                expectedImage = image(buffer)
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        try require(writer.status == .completed && maximumVisible > 0, "Encoded video must contain visible Object nodes")
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: movie))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let decoded = try await generator.image(at: CMTime(value: Int64(chosenFrame), timescale: 30)).image
        let videoPixels = NSBitmapImageRep(cgImage: decoded)
        let expectedPixels = NSBitmapImageRep(cgImage: expectedImage!)
        var objectPixels = 0
        var matchingPixels = 0
        for y in 0..<360 {
            for x in 0..<640 {
                let old = emptyPixels.colorAt(x: x * emptyPixels.pixelsWide / 640, y: y * emptyPixels.pixelsHigh / 360)!.usingColorSpace(.deviceRGB)!
                let expected = expectedPixels.colorAt(x: x * expectedPixels.pixelsWide / 640, y: y * expectedPixels.pixelsHigh / 360)!.usingColorSpace(.deviceRGB)!
                let actual = videoPixels.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                let delta = abs(old.redComponent - expected.redComponent) + abs(old.greenComponent - expected.greenComponent) + abs(old.blueComponent - expected.blueComponent)
                if delta > 0.3 {
                    objectPixels += 1
                    let error = abs(actual.redComponent - expected.redComponent) + abs(actual.greenComponent - expected.greenComponent) + abs(actual.blueComponent - expected.blueComponent)
                    if error < 0.3 { matchingPixels += 1 }
                }
            }
        }
        try NSBitmapImageRep(cgImage: expectedImage!).representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("monitor.png"))
        try videoPixels.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("video.png"))
        try require(objectPixels > 50, "Actual rendered Object pixels must differ from the empty room")
        try require(Double(matchingPixels) / Double(objectPixels) > 0.8, "MP4 must preserve monitor Object pixels: \(matchingPixels)/\(objectPixels)")
        print("PASS real source: \(maximumVisible) visible objects; \(activeFrames.count)/90 active frames; \(matchingPixels)/\(objectPixels) Object pixels match decoded MP4; \(movie.path)")

        // Exercise the production bounded worker pipeline and ordered stitch,
        // comparing both sides of the two-second segment boundary.
        canvas.updateObjects([])
        canvas.beginExportPresentation()
        canvas.objectsAnimating = true
        try player.beginMonitorExportDecode(duration: 3)
        let segmentsDirectory = output.appendingPathComponent("segments", isDirectory: true)
        try? FileManager.default.removeItem(at: segmentsDirectory)
        try FileManager.default.createDirectory(at: segmentsDirectory, withIntermediateDirectories: true)
        let started = Date()
        let durationSetting = ProcessInfo.processInfo.environment["SPATIAL_EXPORT_TEST_DURATION"] ?? "3"
        let exportDuration = durationSetting == "full" ? player.duration : Double(durationSetting) ?? 3
        let exportWidth = Int(ProcessInfo.processInfo.environment["SPATIAL_EXPORT_TEST_WIDTH"] ?? "640") ?? 640
        let exportFPS = Int(ProcessInfo.processInfo.environment["SPATIAL_EXPORT_TEST_FPS"] ?? "30") ?? 30
        let exportHeight = exportWidth * 9 / 16
        let albumBackground: NSColor? = ProcessInfo.processInfo.environment["SPATIAL_EXPORT_TEST_BACKGROUND"] == "album"
            ? PlaybackArtworkPalette(image: player.artwork[source]).monitorBackground(for: testScheme)
            : nil
        let testViewpoint: SpeakerMonitorViewpoint.Orbit? = {
            switch ProcessInfo.processInfo.environment["SPATIAL_EXPORT_TEST_VIEWPOINT"] {
            case "rear": return .init(yaw: SpeakerMonitorViewpoint.rearYaw, pitch: 0, zoom: 1)
            case "left": return .init(yaw: SpeakerMonitorViewpoint.leftYaw, pitch: 0, zoom: 1)
            case "right": return .init(yaw: SpeakerMonitorViewpoint.rightYaw, pitch: 0, zoom: 1)
            case "top": return .init(yaw: SpeakerMonitorViewpoint.overheadYaw, pitch: SpeakerMonitorViewpoint.maximumPitch, zoom: 1)
            default: return SpeakerMonitorViewpoint.anglePreset(for: testStyle)
            }
        }()
        // Export must ignore a square live viewport, light appearance and the
        // transparent surface through which album artwork is normally visible.
        window.setContentSize(NSSize(width: 600, height: 600))
        try await Task.sleep(for: .milliseconds(100))
        canvas.updateSurfaceColor(for: .light, transparent: true)
        canvas.scene?.background.contents = NSColor.magenta
        player.endMonitorExport()
        try player.beginMonitorExportDecode(duration: exportDuration)
        let segments = try await MonitorSegmentRenderer.export(player: player, canvas: canvas,
            duration: exportDuration, width: exportWidth, height: exportHeight, fps: exportFPS,
            directory: segmentsDirectory, viewpoint: testViewpoint, backgroundColor: albumBackground,
            colorScheme: testScheme) { _, _, _, _ in }
        let renderedSeconds = Date().timeIntervalSince(started)
        print("BENCH production render: \(exportDuration)s \(exportWidth)x\(exportHeight) \(exportFPS)fps \(testStyle.rawValue) \(testScheme): \(renderedSeconds)s")
        try require(canvas.currentColorScheme == .light && canvas.hasTransparentBackground,
                    "Export must restore live monitor appearance")
        try require(segments.count == Int(ceil(exportDuration / 2)), "Production export must render every segment")
        let parallelMovie = output.appendingPathComponent("parallel.mp4")
        try? FileManager.default.removeItem(at: parallelMovie)
        try await MonitorSegmentRenderer.assemble(segments: segments, duration: exportDuration, to: parallelMovie)
        let parallelAsset = AVURLAsset(url: parallelMovie)
        let parallelDuration = try await parallelAsset.load(.duration)
        try require(abs(parallelDuration.seconds - exportDuration) < 0.001, "Stitched duration must match source range")
        try require(try await parallelAsset.loadTracks(withMediaType: .audio).isEmpty, "Monitor video export must not include a decoded or muxed audio track")
        let parallelGenerator = AVAssetImageGenerator(asset: parallelAsset)
        parallelGenerator.requestedTimeToleranceBefore = .zero
        parallelGenerator.requestedTimeToleranceAfter = .zero
        parallelGenerator.maximumSize = CGSize(width: 640, height: 360)
        let previewFrame = try await parallelGenerator.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image
        try NSBitmapImageRep(cgImage: previewFrame).representation(using: .png, properties: [:])!
            .write(to: output.appendingPathComponent("parallel-preview.png"))
        for index in [59, 60, 89] where albumBackground == nil && ProcessInfo.processInfo.environment["SPATIAL_EXPORT_TEST_VIEWPOINT"] == nil && exportFPS == 30 {
            try NSBitmapImageRep(cgImage: references[index]!).representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("expected-\(index).png"))
            let decoded = try await parallelGenerator.image(at: CMTime(value: Int64(index), timescale: 30)).image
            let actual = NSBitmapImageRep(cgImage: decoded)
            let expected = NSBitmapImageRep(cgImage: references[index]!)
            var pixels = 0, matches = 0
            var totalError = 0.0
            for y in 0..<360 {
                for x in 0..<640 {
                    let old = emptyPixels.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                    let ref = expected.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                    let got = actual.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                    let delta = abs(old.redComponent - ref.redComponent) + abs(old.greenComponent - ref.greenComponent) + abs(old.blueComponent - ref.blueComponent)
                    if delta > 0.3 {
                        pixels += 1
                        let error = abs(got.redComponent - ref.redComponent) + abs(got.greenComponent - ref.greenComponent) + abs(got.blueComponent - ref.blueComponent)
                        totalError += error
                        if error < 0.4 { matches += 1 }
                    }
                }
            }
            try actual.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("parallel-\(index).png"))
            try require(pixels > 50 && Double(matches) / Double(pixels) > 0.65 && totalError / Double(pixels) < 0.4,
                        "Parallel frame \(index) must match actual monitor Object pixels: \(matches)/\(pixels)")
            print("PASS parallel frame \(index): \(matches)/\(pixels) monitor Object pixels match")
        }
        if let albumBackground {
            let rgb = albumBackground.usingColorSpace(.deviceRGB)!
            let firstFrame = try await parallelGenerator.image(at: .zero).image
            let corner = NSBitmapImageRep(cgImage: firstFrame).colorAt(x: 0, y: 0)!.usingColorSpace(.deviceRGB)!
            let delta = abs(corner.redComponent - rgb.redComponent)
                + abs(corner.greenComponent - rgb.greenComponent)
                + abs(corner.blueComponent - rgb.blueComponent)
            // H.264 quantization shifts dark corner samples slightly; keep the
            // check strict enough to catch a lost background without requiring
            // byte-identical RGB after compression.
            try require(delta < 0.08, "Album artwork background must survive MP4 export: delta=\(delta)")
            print("PASS album artwork static background: RGB \(rgb.redComponent),\(rgb.greenComponent),\(rgb.blueComponent)")
        }
        let reader = try AVAssetReader(asset: parallelAsset)
        let videoTrack = try await parallelAsset.loadTracks(withMediaType: .video).first!
        let readerOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(readerOutput)
        try require(reader.startReading(), "Read stitched samples")
        var sampleCount = 0
        var previousTime = CMTime.negativeInfinity
        while let sample = readerOutput.copyNextSampleBuffer() {
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            try require(time.seconds >= 0 && time.seconds < exportDuration && time > previousTime,
                        "Stitched timestamp out of range or order: \(time.seconds)")
            previousTime = time
            sampleCount += 1
        }
        try require(reader.status == .completed && sampleCount == Int(ceil(exportDuration * Double(exportFPS))), "Stitched video lost or duplicated frames")
        print("PASS ordered parallel silent video export: \(sampleCount) frames / \(exportDuration) seconds at \(exportWidth)x\(exportHeight) \(exportFPS)fps, elapsed \(Date().timeIntervalSince(started))s; \(parallelMovie.path)")
    }

    /// Exercise the private canvas used by the page, including changing the
    /// chosen style and exporting both appearances from the same canvas.
    @MainActor private static func checkStyleParity(output: URL) async throws {
        func makeCanvas(_ style: ObjectMonitorStyle, _ scheme: ColorScheme) -> SpeakerRoomSceneCanvas {
            let canvas = SpeakerRoomSceneCanvas(frame: NSRect(x: 0, y: 0, width: 800, height: 450))
            canvas.updateMonitorStyle(style)
            canvas.updateSurfaceColor(for: scheme)
            canvas.updateSpeakers(SpeakerMonitorLayout(), visible: false)
            canvas.showsObjectNumbers = true
            canvas.updateCamera()
            return canvas
        }
        func compare(_ actual: SCNNode, _ expected: SCNNode, _ path: String) throws {
            try require(actual.isHidden == expected.isHidden, "Visibility differs at \(path)")
            try require(actual.childNodes.count == expected.childNodes.count, "Children differ at \(path)")
            for (a, e) in zip(actual.geometry?.materials ?? [], expected.geometry?.materials ?? []) {
                try require(a !== e, "Export must own its materials at \(path)")
                try require(a.lightingModel == e.lightingModel && a.shaderModifiers == e.shaderModifiers
                            && a.transparency == e.transparency, "Material style differs at \(path)")
                if let ac = a.diffuse.contents as? NSColor, let ec = e.diffuse.contents as? NSColor {
                    try require(ac == ec, "Material color differs at \(path): \(ac) / \(ec)")
                } else if let ai = a.diffuse.contents as? NSImage, let ei = e.diffuse.contents as? NSImage {
                    try require(ai.tiffRepresentation == ei.tiffRepresentation, "Material texture differs at \(path)")
                } else if let ac = a.diffuse.contents as? NSObject, let ec = e.diffuse.contents as? NSObject {
                    try require(ac.isEqual(ec), "Material contents differ at \(path): \(ac) / \(ec)")
                } else {
                    try require(a.diffuse.contents == nil && e.diffuse.contents == nil,
                                "Material content type differs at \(path)")
                }
            }
            for (index, pair) in zip(actual.childNodes, expected.childNodes).enumerated() {
                try compare(pair.0, pair.1, "\(path)/\(pair.1.name ?? String(index))")
            }
        }
        for sourceStyle in ObjectMonitorStyle.allCases {
            for sourceScheme: ColorScheme in [.dark, .light] {
                let source = makeCanvas(sourceStyle, sourceScheme)
                let playbackSize = source.bounds.size
                source.setFrameSize(.zero)
                let copy = source.makeExportCanvas()
                source.setFrameSize(playbackSize)
                try require(copy.bounds.size == playbackSize,
                    "Export must retain the last visible playback canvas aspect after its view is hidden")
                try compare(copy.scene!.rootNode, source.scene!.rootNode, "Initial \(sourceStyle)/\(sourceScheme)")
                try require(copy.exportCameraPoseMatches(source),
                            "Export must preserve the live camera pose and lens at \(sourceStyle)/\(sourceScheme)")
                copy.setExportViewport(CGSize(width: 600, height: 450))
                try require(copy.exportCameraPoseMatches(source),
                            "Changing video aspect must preserve the live camera pose and lens")
                copy.setExportViewport(CGSize(width: 800, height: 450))
                for targetStyle in ObjectMonitorStyle.allCases {
                    for targetScheme: ColorScheme in [.dark, .light] {
                        let expected = makeCanvas(targetStyle, targetScheme)
                        copy.updateMonitorStyle(targetStyle)
                        copy.updateSurfaceColor(for: targetScheme)
                        let orbit = SpeakerMonitorViewpoint.anglePreset(for: targetStyle)
                        copy.prepareExportViewpoint(orbit)
                        expected.prepareExportViewpoint(orbit)
                        try compare(copy.scene!.rootNode, expected.scene!.rootNode,
                            "\(sourceStyle)/\(sourceScheme) -> \(targetStyle)/\(targetScheme)")
                        expected.scene = nil
                    }
                }
                source.scene = nil
                copy.scene = nil
            }
        }
        print("PASS 36 private export canvas style/appearance combinations")

        for style in ObjectMonitorStyle.allCases {
            for scheme: ColorScheme in [.dark, .light] {
                let reference = makeCanvas(style, scheme)
                let canvas = reference.makeExportCanvas()
                canvas.beginExportPresentation()
                let objects = [ADMObjectPosition(id: "test", name: "Object 1", x: -0.4, y: -0.3,
                    z: 0.7, signalLevel: 0.5, visibility: 1, ordinal: 1)]
                reference.updateObjects(objects)
                SCNTransaction.flush()
                let background = SpeakerRoomSceneCanvas.surfaceColor(for: scheme, style: style).usingColorSpace(.sRGB)!
                let segment = try await canvas.makeExportSegment(startFrame: 0, frames: [objects, objects],
                    fps: 30, origin: CACurrentMediaTime(), width: 800, height: 450,
                    backgroundComponents: [background.redComponent, background.greenComponent,
                        background.blueComponent, 1])
                let name = "\(style == .logicPro ? "logic" : style == .dolbyAtmosRenderer ? "room" : "person")-\(scheme)"
                let movie = output.appendingPathComponent("\(name).mp4")
                try? FileManager.default.removeItem(at: movie)
                _ = try await segment.render(to: movie, width: 800, height: 450, fps: 30)
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: movie))
                let decoded = try await generator.image(at: .zero).image
                let actual = NSBitmapImageRep(cgImage: decoded)
                let snapshot = reference.snapshot().cgImage(forProposedRect: nil, context: nil, hints: nil)!
                let context = CGContext(data: nil, width: 800, height: 450, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.setFillColor(background.cgColor)
                context.fill(CGRect(x: 0, y: 0, width: 800, height: 450))
                context.draw(snapshot, in: CGRect(x: 0, y: 0, width: 800, height: 450))
                let expected = NSBitmapImageRep(cgImage: context.makeImage()!)
                try actual.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("\(name)-video.png"))
                try expected.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("\(name)-monitor.png"))
                var error = 0.0, samples = 0
                var screenError = 0.0, screenSamples = 0
                for y in stride(from: 40, to: 410, by: 2) {
                    for x in stride(from: 100, to: 700, by: 2) {
                        let a = actual.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                        let e = expected.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                        if style == .dolbyAtmosRenderer && scheme == .light &&
                            min(e.redComponent, e.greenComponent, e.blueComponent) > 0.96 {
                            screenError += Double(abs(a.redComponent - e.redComponent) + abs(a.greenComponent - e.greenComponent)
                                + abs(a.blueComponent - e.blueComponent)) / 3
                            screenSamples += 1
                        }
                        guard max(abs(e.redComponent - background.redComponent),
                                  abs(e.greenComponent - background.greenComponent),
                                  abs(e.blueComponent - background.blueComponent)) > 12.0 / 255 else { continue }
                        error += Double(abs(a.redComponent - e.redComponent) + abs(a.greenComponent - e.greenComponent)
                            + abs(a.blueComponent - e.blueComponent)) / 3
                        samples += 1
                    }
                }
                let meanError = error / Double(samples) * 255
                print("PARITY \(name): mean RGB error \(meanError) / 255")
                try require(samples > 1_000 && meanError < 5, "Encoded \(name) appearance must match monitor: \(meanError)")
                if style == .dolbyAtmosRenderer && scheme == .light {
                    try require(screenSamples > 20 && screenError / Double(screenSamples) * 255 < 8,
                        "Light screen must retain its bright material in the encoded video")
                }
                canvas.scene = nil
                reference.scene = nil
            }
        }
    }

    @MainActor private static func checkCancelledSessionCacheReuse(source: URL, resources: URL) async throws {
        let player = PlaybackModel(resources: resources)
        player.objectRenderer = .dolby
        player.dolbyResearchCompatibility = true
        player.volume = 0
        player.files = [source]

        try await player.prepareMonitorExportSource(source)
        try player.beginMonitorExportDecode(duration: 3)
        let first = try await player.monitorExportFrames(startFrame: 0, count: 90, duration: 3, fps: 30)
        try require(first.contains { !$0.isEmpty }, "First export session must provide Object frames")

        // Production cleanup stops playback first, then cancels an export-only
        // monitor session. The second request keeps the same file selected.
        player.stop()
        player.endMonitorExport()
        try await player.prepareMonitorExportSource(source)
        try player.beginMonitorExportDecode(duration: 3)
        let second = try await player.monitorExportFrames(startFrame: 0, count: 90, duration: 3, fps: 30)
        try require(second.contains { !$0.isEmpty }, "A repeated export must replace its cancelled cached session: \(player.monitorExportDiagnostic(duration: 3))")
        player.stop()
        player.endMonitorExport()
        print("PASS repeated Dolby export replaces cancelled cached Object session")
    }
}
