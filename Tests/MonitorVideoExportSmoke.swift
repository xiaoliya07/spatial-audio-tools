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

        let state = MonitorExportFixtureState()
        // Construct the same export sheet before makeNSView registers a canvas.
        let sheet = MonitorVideoExportView(player: player, canvasReference: state.reference)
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
        canvas.updateMonitorStyle(.dolbyAtmosRenderer)
        canvas.updateSurfaceColor(for: .dark)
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
            try require(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: 30)), "Append frame")
            if visible > maximumVisible {
                maximumVisible = visible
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
    }
}
