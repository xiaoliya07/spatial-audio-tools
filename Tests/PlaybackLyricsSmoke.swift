import AVFoundation
import AppKit
import Foundation
import QuartzCore

@main
struct PlaybackLyricsSmoke {
    @MainActor static func main() async throws {
        let navigation = WorkspaceNavigation()
        precondition(navigation.playlistPresented && !navigation.lyricsPresented)
        navigation.lyricsPresented = true
        precondition(navigation.inspectorPresented && !navigation.playlistPresented)
        navigation.playlistPresented = false // A stale close must not close the other panel.
        precondition(navigation.lyricsPresented)
        navigation.playlistPresented = true
        precondition(!navigation.lyricsPresented)
        navigation.lyricsPresented = true
        navigation.inspectorPresented = false
        precondition(!navigation.playlistPresented && !navigation.lyricsPresented)
        print("PASS lyrics and playlist share an exclusive, dismissible inspector")

        let timeline = PlaybackLyricsDocument("""
        [ti:Not displayed]
        [ar:Not displayed either]
        [offset:+250]
        [00:10.50]第一句
        [00:02.00][00:20.000]Repeated line
        [00:10.50]翻译
        [00:15.00]
        [01:02:03.125]Long track
        """)
        precondition(timeline.cues.map(\.time) == [1.75, 10.25, 14.75, 19.75, 3722.875])
        precondition(timeline.cues[1].text == "第一句\n翻译")
        precondition(timeline.cues[2].text.isEmpty)
        precondition(timeline.cues.allSatisfy { !$0.text.contains("[") })
        precondition(timeline.activeCueIndex(at: 1.749) == nil)
        precondition(timeline.activeCueIndex(at: 1.75) == 0)
        precondition(timeline.activeCueIndex(at: 10.25) == 1)
        precondition(timeline.activeCueIndex(at: 18) == 2)
        precondition(timeline.activeCueIndex(at: 3800) == 4)
        precondition(timeline.activeCueIndex(at: 3) == 0) // Backward seek.
        precondition(timeline.activeCueIndex(at: .nan) == nil)
        precondition(timeline.scrollCueIndex(at: 1.02, preDelay: 0.72) == nil)
        precondition(timeline.scrollCueIndex(at: 1.04, preDelay: 0.72) == 0)
        precondition(timeline.scrollCueIndex(at: 9.55, preDelay: 0.72) == 1)
        precondition(timeline.scrollCueIndex(at: 10.25, preDelay: 0.72) == 1)
        precondition(timeline.scrollCueIndex(at: 10.25, preDelay: 0) == 1)
        precondition(PlaybackLyricsDocument("[offset:-500]\n[00:01.00]Delayed").cues.first?.time == 1.5)
        let plain = PlaybackLyricsDocument("[ti:Hidden]\nPlain line\n第二行")
        precondition(plain.cues.isEmpty && plain.plainLines == ["Plain line", "第二行"])
        let enhanced = PlaybackLyricsDocument("[00:01.00]<00:01.00>Hello <00:01.50>world\n译文")
        precondition(enhanced.cues.first?.text == "Hello world\n译文")
        let invalid = PlaybackLyricsDocument("[00:99.00]Invalid time\n[00:NaN]Invalid number")
        precondition(invalid.cues.isEmpty)
        print("PASS LRC timestamps, repeat tags, metadata, offsets, translations, interludes, long tracks and backward seeks")
        try await verifyLyricsMotion()

        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let expected = "第一行歌词\nSecond line — café\n\n第三行 🎵"
        let samples: [(String, String, String?, String?)] = [
            ("m4a", "aac", "lyrics", expected),
            ("mp3", "libmp3lame", "lyrics", expected),
            ("flac", "flac", "UNSYNCEDLYRICS", expected),
            ("mka", "flac", "LYRICS-eng", expected),
            ("m4a", "aac", nil, nil),
            ("flac", "flac", "lyrics", " \r\n ")
        ]
        for (index, sample) in samples.enumerated() {
            let (ext, codec, tag, value) = sample
            let file = directory.appendingPathComponent("lyrics-\(index).\(ext)")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: CommandLine.arguments[2])
            var arguments = ["-v", "error", "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo", "-t", "0.1", "-c:a", codec]
            if let tag, let value { arguments += ["-metadata", "\(tag)=\(value)"] }
            // Matroska commonly stores lyrics on the audio stream, not the container.
            if ext == "mka" { arguments += ["-metadata:s:a:0", "LYRICS-eng=\(expected)"] }
            process.arguments = arguments + ["-y", file.path]
            try process.run()
            process.waitUntilExit()
            precondition(process.terminationStatus == 0)
            let lyrics = try await PlaybackLyricsReader.read(file)
            precondition(lyrics == (index < 4 ? expected : nil), "Unexpected lyrics for \(ext): \(String(describing: lyrics))")
            print("PASS \(ext) \(tag ?? "no lyrics"): Unicode, multiline and empty lyric handling")
        }
        let lrcFile = directory.appendingPathComponent("timed-lyrics.m4a")
        let writer = Process()
        writer.executableURL = URL(fileURLWithPath: CommandLine.arguments[2])
        writer.arguments = ["-v", "error", "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo", "-t", "0.1",
                            "-c:a", "aac", "-metadata", "lyrics=[00:01.00]First line\n[00:02.50]第二句", "-y", lrcFile.path]
        try writer.run()
        writer.waitUntilExit()
        precondition(writer.terminationStatus == 0)
        let stored = try await PlaybackLyricsReader.read(lrcFile)
        let storedTimeline = PlaybackLyricsDocument(stored!)
        precondition(storedTimeline.cues.map(\.time) == [1, 2.5])
        precondition(storedTimeline.cues.map(\.text) == ["First line", "第二句"])
        print("PASS embedded M4A LRC tags become timed, timestamp-free lyrics")
        let cancelled = Task { try await PlaybackLyricsReader.read(directory.appendingPathComponent("lyrics-0.m4a")) }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            preconditionFailure("Cancelled reads must not publish stale lyrics")
        } catch is CancellationError { print("PASS cancelled reads cannot return stale lyrics after a track change") }
    }

    @MainActor private static func verifyLyricsMotion() async throws {
        let source = (0..<90).map { index in
            String(format: "[%02d:%02d.00]", index * 3 / 60, index * 3 % 60)
                + (index.isMultiple(of: 3) ? "这是可以点按跳转的歌词\nA translated lyric line" : "Another lyric line \(index + 1)")
        }.joined(separator: "\n")
        let document = PlaybackLyricsDocument(source)
        let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 280, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 280, height: 600))
        window.contentView = canvas
        var seeks: [Double] = []
        func configure(_ index: Int, presented: Bool = true, reduced: Bool = false) {
            canvas.configure(document: document, activeCue: index, scrollCue: index,
                canSeek: true, isPresented: presented, reduceMotion: reduced,
                increasedContrast: false, seek: { seeks.append($0) })
            canvas.layoutSubtreeIfNeeded()
        }
        defer { canvas.suspend(); window.close() }
        configure(0)
        canvas.displayFrame(at: CACurrentMediaTime() + 1)
        precondition(canvas.accessibilityChildren()?.count == document.cues.count)
        precondition(canvas.manualOffset == 0)
        // Exercise real wheel events, including both clamp directions.
        let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                            wheel1: -150, wheel2: 0, wheel3: 0)!
        canvas.scrollWheel(with: NSEvent(cgEvent: wheel)!)
        precondition(canvas.browsing && canvas.manualOffset < 0)
        canvas.scroll(by: -1_000_000)
        let minimum = canvas.manualOffset
        canvas.scroll(by: -1_000_000)
        precondition(canvas.manualOffset == minimum)
        canvas.scroll(by: 1_000_000)
        precondition(canvas.manualOffset == 0)
        // Accessibility press follows the same seek path as a pointer click.
        let children = canvas.accessibilityChildren() as! [NSAccessibilityElement]
        precondition(children[7].accessibilityPerformPress())
        precondition(seeks == [21] && !canvas.browsing)
        configure(7)
        canvas.displayFrame(at: CACurrentMediaTime() + 1)
        let screen = canvas.screenFrame(for: 7)
        let point = window.convertPoint(fromScreen: NSPoint(x: screen.midX, y: screen.midY))
        func mouse(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: CACurrentMediaTime(),
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        canvas.mouseDown(with: mouse(.leftMouseDown, point))
        canvas.mouseUp(with: mouse(.leftMouseUp, point))
        precondition(seeks == [21, 21])
        canvas.mouseDown(with: mouse(.leftMouseDown, point))
        let draggedPoint = NSPoint(x: point.x, y: point.y + 90)
        canvas.mouseDragged(with: mouse(.leftMouseDragged, draggedPoint))
        canvas.mouseUp(with: mouse(.leftMouseUp, draggedPoint))
        precondition(seeks == [21, 21] && canvas.browsing, "Dragging must not seek")
        print("PASS native lyric wheel, drag, bounds and pointer/accessibility seek without accidental drag activation")

        // Hidden/revealed lyrics resume at the current cue, with the full document intact.
        configure(30, presented: false)
        configure(30)
        canvas.displayFrame(at: CACurrentMediaTime() + 1)
        precondition(!canvas.browsing && canvas.manualOffset == 0)
        let retainedLayers = canvas.layer!.sublayers!
        let beforeY = retainedLayers[31].position.y
        configure(31)
        let start = CACurrentMediaTime()
        canvas.displayFrame(at: start)
        precondition(retainedLayers[30].frame.maxY > canvas.bounds.height * 0.08,
                     "Completed lyrics must move to their destination rather than teleport")
        var frameCosts: [Double] = []
        var intermediatePositions: [CGFloat] = []
        var outgoingPositions: [CGFloat] = []
        for frame in 0..<60 {
            let begin = CACurrentMediaTime()
            canvas.displayFrame(at: start + Double(frame) / 60)
            frameCosts.append(CACurrentMediaTime() - begin)
            intermediatePositions.append(retainedLayers[31].position.y)
            outgoingPositions.append(retainedLayers[30].position.y)
        }
        precondition(Set(intermediatePositions).count > 12, "Lyric motion must have intermediate frames")
        precondition(retainedLayers[31].position.y < beforeY)
        precondition(zip(retainedLayers, canvas.layer!.sublayers!).allSatisfy { $0 === $1 }, "Frames must reuse glyph layers")
        let p95 = frameCosts.sorted()[57] * 1000
        print(String(format: "PASS 60 Hz lyric interpolation with retained glyphs; frame update p95 %.3f ms", p95))
        precondition(Set(outgoingPositions).count > 12, "Outgoing lyrics need visible intermediate motion")
        precondition(zip(outgoingPositions, outgoingPositions.dropFirst()).allSatisfy { $1 <= $0 },
                     "Outgoing lyrics must move continuously toward their destination")
        precondition(outgoingPositions[1] < outgoingPositions[0], "Outgoing motion must begin without a delay")
        precondition(abs(outgoingPositions[28] - outgoingPositions.last!) < 0.1,
                     "Outgoing lyrics must clear their space ahead of incoming lyrics")
        print("PASS completed lyrics move continuously without delay, pausing or teleporting")
        configure(40, reduced: true)
        canvas.displayFrame(at: CACurrentMediaTime())
        precondition(abs(retainedLayers[40].position.y - canvas.bounds.height * 0.045) < 0.1)
        canvas.configure(document: document, activeCue: 40, scrollCue: 40, canSeek: false,
            isPresented: true, reduceMotion: true, increasedContrast: true, seek: { seeks.append($0) })
        precondition(!canvas.activateCue(0) && seeks == [21, 21])
        print("PASS hidden-panel recovery, reduced motion and disabled lyric seeking")
    }
}
