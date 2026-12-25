import AVFoundation
import AppKit
import Foundation
import QuartzCore
import SwiftUI

private extension CALayer {
    var lyricCueLayers: [CALayer] { (sublayers ?? []).filter { $0.sublayers?.first is LyricsTextLayer } }
}

@main
struct PlaybackLyricsSmoke {
    private static func require(_ condition: @autoclosure () -> Bool, _ message: String = "Assertion failed", line: UInt = #line) {
        if !condition() { fatalError("Line \(line): \(message)") }
    }
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        let navigation = WorkspaceNavigation()
        require(navigation.playlistPresented && !navigation.lyricsPresented)
        navigation.lyricsPresented = true
        require(navigation.inspectorPresented && !navigation.playlistPresented)
        navigation.playlistPresented = false // A stale close must not close the other panel.
        require(navigation.lyricsPresented)
        navigation.playlistPresented = true
        require(!navigation.lyricsPresented)
        navigation.lyricsPresented = true
        navigation.inspectorPresented = false
        require(!navigation.playlistPresented && !navigation.lyricsPresented)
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
        require(timeline.cues.map(\.time) == [1.75, 10.25, 14.75, 19.75, 3722.875])
        require(timeline.cues[1].text == "第一句\n翻译")
        require(timeline.cues[2].text.isEmpty)
        require(timeline.cues.allSatisfy { !$0.text.contains("[") })
        require(timeline.activeCueIndex(at: 1.749) == nil)
        require(timeline.activeCueIndex(at: 1.75) == 0)
        require(timeline.activeCueIndex(at: 10.25) == 1)
        require(timeline.activeCueIndex(at: 18) == 2)
        require(timeline.activeCueIndex(at: 3800) == 4)
        require(timeline.activeCueIndex(at: 3) == 0) // Backward seek.
        require(timeline.activeCueIndex(at: .nan) == nil)
        require(timeline.scrollCueIndex(at: 1.02, preDelay: 0.72) == nil)
        require(timeline.scrollCueIndex(at: 1.04, preDelay: 0.72) == 0)
        require(timeline.scrollCueIndex(at: 9.55, preDelay: 0.72) == 1)
        require(timeline.scrollCueIndex(at: 10.25, preDelay: 0.72) == 1)
        require(timeline.scrollCueIndex(at: 10.25, preDelay: 0) == 1)
        require(abs(PlaybackLyricsTiming.presentationTime(at: 10) - 10.1) < 0.00001
                && timeline.activeCueIndex(at: PlaybackLyricsTiming.presentationTime(at: 1.65)) == 0,
                "The lyric presentation clock must advance both cue activation and animation by 100 ms")
        require(PlaybackLyricsDocument("[offset:-500]\n[00:01.00]Delayed").cues.first?.time == 1.5)
        let plain = PlaybackLyricsDocument("[ti:Hidden]\nPlain line\n第二行")
        require(plain.cues.isEmpty && plain.plainLines == ["Plain line", "第二行"])
        let enhanced = PlaybackLyricsDocument("[00:01.00]<00:01.00>Hello <00:01.50>world\n译文")
        require(enhanced.cues.first?.text == "Hello world\n译文")
        let invalid = PlaybackLyricsDocument("[00:99.00]Invalid time\n[00:NaN]Invalid number")
        require(invalid.cues.isEmpty)
        let untimedTTML = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="None">
          <head><metadata><itunes:translations/></metadata></head>
          <body dur="38.472"><div><p>First &amp; <span>second</span></p><p>Final line</p></div></body>
        </tt>
        """)
        require(untimedTTML.cues.isEmpty && untimedTTML.plainLines == ["First & second", "Final line"])
        let truncatedTTML = PlaybackLyricsDocument("<tt><body><d")
        require(truncatedTTML.cues.isEmpty && truncatedTTML.plainLines.isEmpty)

        let ttml = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" itunes:timing="Word"><head><metadata><ttm:agent type="person" xml:id="v1"/></metadata></head><body><div begin="10.352"><p begin="10.352" end="12.951" itunes:key="L1" ttm:agent="v1"><span begin="10.352" end="11.117">다친대도</span> <span begin="11.117" end="13.117">(hold me)</span> <span begin="11.423" end="11.787">길을</span> <span begin="11.787" end="12.307">Kiss</span> <span begin="12.508" end="12.951">me</span> <span begin="12.000" end="14.000">lasting</span></p><p begin="13.231" end="15.849"><span begin="13.231" end="13.594">쉽지</span> <span ttm:role="x-translation">easy</span></p></div></body></tt>
        """)
        require(ttml.cues.count == 2 && ttml.cues[0].time == 10.352,
                "TTML paragraphs must become timestamped lyric lines")
        require(ttml.cues[0].text == "다친대도 길을 Kiss me lasting" && ttml.cues[0].subtitle == "hold me"
                && ttml.cues[0].words.map(\.text) == ["다친대도", "hold me", "길을", "Kiss", "me", "lasting"]
                && ttml.cues[0].words[1].isSublyric,
                "TTML word spans, spacing and parenthetical secondary lyrics must be retained")
        require(!ttml.cues[0].subtitleFollowsMain,
                "A parenthetical in the middle of a lyric must retain its distinct placement")
        require(ttml.cues[0].words[3].start == 11.787 && ttml.cues[0].words[3].end == 12.307
                && ttml.cues[0].words[5].end - ttml.cues[0].words[5].start == 2
                && ttml.cues[1].text == "쉽지",
                "TTML word timing, long words and translation-role filtering must be preserved")
        try verifyIntroWaitingIndicator()
        try verifyTTMLWordRendering(ttml)
        try verifyTrailingParentheticalEntrance()
        try verifyStableGlyphDrawing()
        try await verifyLyricPreparation()
        try verifyReferenceTypography()
        try verifyLineLiftAndBrush()
        try verifyLyricsAppearanceAndActivation()
        try verifyReferenceHandoff()
        try verifySequentialRowFollow()
        try verifyAdjacentCueDepartureSpeed()
        try verifyCompletedCueDeparture()
        try verifyGapHandoff()
        print("PASS Apple Music TTML words, long timing and parenthetical secondary lyrics")
        print("PASS LRC timestamps, repeat tags, metadata, offsets, translations, interludes, long tracks and backward seeks")
        try await verifyLyricsMotion()
        try await verifyLyricsTitlebarLayout()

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
            require(process.terminationStatus == 0)
            let lyrics = try await PlaybackLyricsReader.read(file)
            require(lyrics == (index < 4 ? expected : nil), "Unexpected lyrics for \(ext): \(String(describing: lyrics))")
            print("PASS \(ext) \(tag ?? "no lyrics"): Unicode, multiline and empty lyric handling")
        }
        let lrcFile = directory.appendingPathComponent("timed-lyrics.m4a")
        let writer = Process()
        writer.executableURL = URL(fileURLWithPath: CommandLine.arguments[2])
        writer.arguments = ["-v", "error", "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo", "-t", "0.1",
                            "-c:a", "aac", "-metadata", "lyrics=[00:01.00]First line\n[00:02.50]第二句", "-y", lrcFile.path]
        try writer.run()
        writer.waitUntilExit()
        require(writer.terminationStatus == 0)
        let stored = try await PlaybackLyricsReader.read(lrcFile)
        let storedTimeline = PlaybackLyricsDocument(stored!)
        require(storedTimeline.cues.map(\.time) == [1, 2.5])
        require(storedTimeline.cues.map(\.text) == ["First line", "第二句"])
        print("PASS embedded M4A LRC tags become timed, timestamp-free lyrics")
        let base = lrcFile.deletingPathExtension()
        let siblingLRC = base.appendingPathExtension("lrc")
        let siblingTTML = base.appendingPathExtension("ttml")
        try "[00:03.00]本地歌词".write(to: siblingLRC, atomically: true, encoding: .utf16)
        let local = try await PlaybackLyricsReader.read(lrcFile)
        require(local == "[00:03.00]本地歌词")
        let xml = #"<tt><body><div><p begin="4s" end="5s">逐行</p></div></body></tt>"#
        try xml.write(to: siblingTTML, atomically: true, encoding: .utf8)
        let preferred = try await PlaybackLyricsReader.read(lrcFile)
        require(preferred == xml)
        try "<tt><body>".write(to: siblingTTML, atomically: true, encoding: .utf8)
        let fallback = try await PlaybackLyricsReader.read(lrcFile)
        require(fallback == local)
        print("PASS sibling TTML and UTF-16 LRC precedence and fallback")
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
                increasedContrast: false, seek: { seeks.append($0) },
                playbackTime: { document.cues[index].time }, isPlaying: true)
            canvas.layoutSubtreeIfNeeded()
        }
        defer { canvas.suspend(); window.close() }
        configure(0)
        canvas.displayFrame(at: CACurrentMediaTime() + 1)
        require(canvas.accessibilityChildren()?.count == document.cues.count)
        require(canvas.manualOffset == 0)
        // Exercise real wheel events, including both clamp directions.
        let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                            wheel1: -150, wheel2: 0, wheel3: 0)!
        canvas.scrollWheel(with: NSEvent(cgEvent: wheel)!)
        require(canvas.browsing && canvas.manualOffset < 0)
        canvas.scroll(by: -1_000_000)
        let minimum = canvas.manualOffset
        canvas.scroll(by: -1_000_000)
        require(canvas.manualOffset == minimum)
        canvas.scroll(by: 1_000_000)
        require(canvas.manualOffset == 0)
        canvas.displayFrame(at: CACurrentMediaTime() + 1)
        let hoverFrame = canvas.screenFrame(for: 1)
        let hoverPoint = window.convertPoint(fromScreen: NSPoint(x: hoverFrame.midX, y: hoverFrame.midY))
        func pointer(_ type: NSEvent.EventType) -> NSEvent {
            if type == .mouseExited {
                return NSEvent.enterExitEvent(with: type, location: hoverPoint, modifierFlags: [],
                    timestamp: CACurrentMediaTime(), windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, trackingNumber: 0, userData: nil)!
            }
            return NSEvent.mouseEvent(with: type, location: hoverPoint, modifierFlags: [], timestamp: CACurrentMediaTime(),
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
        }
        canvas.mouseMoved(with: pointer(.mouseMoved))
        canvas.displayFrame(at: CACurrentMediaTime() + 1.1)
        canvas.displayFrame(at: CACurrentMediaTime() + 1.5)
        let hoveredRow = canvas.layer!.lyricCueLayers[1]
        let hoveredText = (hoveredRow.sublayers!.first as! CATextLayer).string as! NSAttributedString
        require(hoveredRow.opacity == 1
                && (hoveredText.attribute(.foregroundColor, at: 0, effectiveRange: nil) as! NSColor).alphaComponent == 1,
                "Hovering a browsed cue must brighten the whole sentence")
        canvas.mouseExited(with: pointer(.mouseExited))
        canvas.displayFrame(at: CACurrentMediaTime() + 1.6)
        canvas.displayFrame(at: CACurrentMediaTime() + 2)
        require(hoveredRow.opacity < 0.5 && seeks.isEmpty,
                "Leaving a hovered lyric must restore its normal brightness without seeking")
        print("PASS pointer hover brightens the entire lyric and restores playback styling on exit")
        // Accessibility press follows the same seek path as a pointer click.
        let children = canvas.accessibilityChildren() as! [NSAccessibilityElement]
        require(children[7].accessibilityPerformPress())
        require(seeks == [21] && !canvas.browsing)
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
        require(seeks == [21, 21])
        canvas.mouseDown(with: mouse(.leftMouseDown, point))
        let draggedPoint = NSPoint(x: point.x, y: point.y + 90)
        canvas.mouseDragged(with: mouse(.leftMouseDragged, draggedPoint))
        canvas.mouseUp(with: mouse(.leftMouseUp, draggedPoint))
        require(seeks == [21, 21] && canvas.browsing, "Dragging must not seek")
        print("PASS native lyric wheel, drag, bounds and pointer/accessibility seek without accidental drag activation")
        canvas.displayFrame(at: CACurrentMediaTime() + 1)
        if !canvas.layer!.lyricCueLayers.allSatisfy({ $0.sublayers![1].opacity == 0 }) {
            fatalError("Manual browsing must show sharp lyrics throughout the list")
        }
        try await Task.sleep(for: .seconds(4.6))
        canvas.displayFrame(at: CACurrentMediaTime() + 1)
        if canvas.browsing { fatalError("Automatic following must resume after the browsing timeout") }
        if !canvas.layer!.lyricCueLayers.contains(where: { !$0.isHidden && $0.sublayers![1].opacity > 0.1 }) {
            fatalError("Automatic following must restore the lyrics' blur")
        }
        print("PASS manual browsing removes blur and automatic following restores it")

        // Hidden/revealed lyrics resume at the current cue, with the full document intact.
        configure(30, presented: false)
        configure(30)
        require(!canvas.browsing && canvas.manualOffset == 0)
        let retainedLayers = canvas.layer!.lyricCueLayers
        require(abs(retainedLayers[30].position.y - (42 + (canvas.bounds.height - 42) * 0.025)) < 0.1,
                     "Revealing lyrics must position the current cue before the first display tick")
        require(Set(retainedLayers.map { $0.position.y }).count == document.cues.count,
                     "Revealing lyrics must not expose rows piled at their default position")
        print("PASS lyrics are fully positioned before the inspector reveals them")
        canvas.displayFrame(at: CACurrentMediaTime() + 1)
        let beforeY = retainedLayers[31].position.y
        let start = CACurrentMediaTime()
        configure(31)
        canvas.displayFrame(at: start)
        require(retainedLayers[30].frame.maxY > canvas.bounds.height * 0.08,
                     "Completed lyrics must move to their destination rather than teleport")
        var frameCosts: [Double] = []
        var intermediatePositions: [CGFloat] = []
        var outgoingPositions: [CGFloat] = []
        var incomingBrightness: [Float] = []
        var outgoingBrightness: [Float] = []
        let followingBeforeY = [retainedLayers[32].position.y, retainedLayers[33].position.y]
        var followingPositions: [[CGFloat]] = [[], []]
        for frame in 0..<60 {
            let begin = CACurrentMediaTime()
            canvas.displayFrame(at: start + Double(frame) / 60)
            frameCosts.append(CACurrentMediaTime() - begin)
            intermediatePositions.append(retainedLayers[31].position.y)
            outgoingPositions.append(retainedLayers[30].position.y)
            incomingBrightness.append(retainedLayers[31].opacity)
            outgoingBrightness.append(retainedLayers[30].opacity)
            for offset in 0..<2 {
                followingPositions[offset].append(retainedLayers[32 + offset].position.y)
            }
        }
        require(Set(intermediatePositions).count > 12, "Lyric motion must have intermediate frames")
        require(retainedLayers[31].position.y < beforeY)
        require(zip(retainedLayers, canvas.layer!.lyricCueLayers).allSatisfy { $0 === $1 }, "Frames must reuse glyph layers")
        let p95 = frameCosts.sorted()[57] * 1000
        print(String(format: "PASS 60 Hz lyric interpolation with retained glyphs; frame update p95 %.3f ms", p95))
        require(Set(outgoingPositions).count > 12, "Outgoing lyrics need visible intermediate motion")
        require(zip(outgoingPositions, outgoingPositions.dropFirst()).allSatisfy { $1 <= $0 },
                     "Outgoing lyrics must move continuously toward their destination")
        require(outgoingPositions[8] < outgoingPositions[0] && outgoingBrightness[8] < 1,
                     "The previous cue must move and dim together during the handoff")
        // Incoming brightness follows its 35 ms stagger and entrance lead;
        // sample near the outgoing row's 550 ms completion, not at 500 ms.
        require(incomingBrightness[16] > incomingBrightness[0] && outgoingBrightness[16] > outgoingBrightness.last!
                && incomingBrightness[34] > 0.9,
                     "Incoming brightening and outgoing dimming must overlap without a dark pause")
        require(abs(outgoingPositions[34] - outgoingPositions.last!) < 0.1,
                     "Outgoing lyrics must clear their space ahead of incoming lyrics")
        require(retainedLayers[30].opacity > 0.2,
                     "Previous lyrics must remain visible above the current cue")
        require(Set(incomingBrightness).count > 12 && Set(outgoingBrightness).count > 8,
                     "Both brightening and dimming need visible intermediate frames")
        require(incomingBrightness[6] < 0.65 && outgoingBrightness[6] > 0.4 && outgoingBrightness[6] < 1,
                     "Cue changes must ease brightness over time instead of switching abruptly")
        require(zip(incomingBrightness, incomingBrightness.dropFirst()).allSatisfy { $1 >= $0 }
                     && zip(outgoingBrightness, outgoingBrightness.dropFirst()).allSatisfy { $1 <= $0 },
                     "Brightness must change continuously in both directions")
        require(incomingBrightness.last! == 1 && abs(outgoingBrightness.last! - 0.4) < 0.001)
        print("PASS lyrics brighten and dim gradually with continuous intermediate frames")
        print("PASS outgoing dimming overlaps incoming brightening during the line transition")
        let travel = beforeY - intermediatePositions.last!
        let progress = intermediatePositions.map { (beforeY - $0) / travel }
        require(zip(intermediatePositions, intermediatePositions.dropFirst()).allSatisfy { $1 <= $0 },
                     "Incoming lyrics must settle without bouncing past the reading position")
        require(progress[18] > 0.55 && progress[18] < 0.85,
                     "Incoming lyrics should cover most of the distance early in the transition")
        require(progress[28] > 0.9 && progress[28] < 0.995,
                     "Incoming lyrics need a visible deceleration tail rather than an abrupt stop")
        let followingProgress = (0..<2).map { offset in
            followingPositions[offset].map { (followingBeforeY[offset] - $0) / travel }
        }
        require(progress[17] > followingProgress[0][17] + 0.04
                     && followingProgress[0][17] > followingProgress[1][17] + 0.04,
                     "Each following lyric must start after the row above it")
        func arrivalFrame(_ samples: [CGFloat]) -> Int { samples.firstIndex { $0 >= 0.99 }! }
        // Two following rows add 90 ms; allow the next 60 Hz frame boundary.
        require(arrivalFrame(followingProgress[1]) - arrivalFrame(progress) <= 6,
                     "Staggered rows must settle within their 90 ms delay plus one display frame")
        print("PASS lyric transitions have an early lift, soft landing and ordered row stagger")
        let highRefreshBeforeY = retainedLayers[32].position.y
        let highRefreshStart = CACurrentMediaTime()
        configure(32)
        var highRefreshPositions: [CGFloat] = []
        for frame in 0..<120 {
            canvas.displayFrame(at: highRefreshStart + Double(frame) / 120)
            highRefreshPositions.append(retainedLayers[32].position.y)
        }
        require(Set(highRefreshPositions).count > 24, "High refresh displays need additional intermediate frames")
        require(zip(highRefreshPositions, highRefreshPositions.dropFirst()).allSatisfy { $1 <= $0 },
                     "120 Hz interpolation must remain continuous")
        require(abs(retainedLayers[32].position.y - (42 + (canvas.bounds.height - 42) * 0.025)) < 0.1,
                     "High refresh interpolation must reach the same reading position")
        let highRefreshTravel = highRefreshBeforeY - highRefreshPositions.last!
        for frame in 0..<60 {
            let highRefreshProgress = (highRefreshBeforeY - highRefreshPositions[frame * 2]) / highRefreshTravel
            // Configuring the two runs uses wall time; allow a few milliseconds
            // of scheduling variation while still enforcing the same curve.
            require(abs(highRefreshProgress - progress[frame]) < 0.06,
                         "60 Hz and 120 Hz must follow the same transition timing")
        }
        print("PASS 120 Hz lyric interpolation with continuous motion and exact final position")
        configure(33)
        canvas.displayFrame(at: CACurrentMediaTime() + 0.32)
        let interruptedY = retainedLayers[34].position.y
        configure(34)
        let restart = CACurrentMediaTime()
        canvas.displayFrame(at: restart)
        require(abs(retainedLayers[34].position.y - interruptedY) < 0.1,
                     "A fast cue change must continue from the visible position")
        canvas.displayFrame(at: restart + 1)
        require(abs(retainedLayers[34].position.y - (42 + (canvas.bounds.height - 42) * 0.025)) < 0.1)
        print("PASS interrupted lyric transitions preserve their visible position and reach the new cue")
        canvas.scroll(by: 120)
        for frame in 0..<30 { canvas.displayFrame(at: restart + 1 + Double(frame) / 60) }
        require(!retainedLayers[33].isHidden && retainedLayers[33].opacity > 0.2,
                     "Browsing backward must reveal previously departed lyrics")
        print("PASS previous lyrics remain visible in automatic following and browsing")
        configure(34, presented: false)
        configure(34)
        configure(40, reduced: true)
        canvas.displayFrame(at: CACurrentMediaTime())
        require(abs(retainedLayers[40].position.y - (42 + (canvas.bounds.height - 42) * 0.025)) < 0.1)
        canvas.configure(document: document, activeCue: 40, scrollCue: 40, canSeek: false,
            isPresented: true, reduceMotion: true, increasedContrast: true, seek: { seeks.append($0) },
            playbackTime: { document.cues[40].time })
        require(!canvas.activateCue(0) && seeks == [21, 21])
        print("PASS hidden-panel recovery, reduced motion and disabled lyric seeking")
    }

    @MainActor private static func verifyLyricsTitlebarLayout() async throws {
        let document = PlaybackLyricsDocument("[00:00.00]Previous lyric\n[00:03.00]Current lyric\n[00:06.00]Next lyric")
        let surface = PlaybackLyricsSurface(document: document, activeCue: 1, scrollCue: 1,
            canSeek: false, isPresented: true, reduceMotion: false, increasedContrast: false,
            playbackTime: { 3 }, seek: { _ in })
        let host = NSHostingView(rootView: SplitColumnHost(content:
            surface.ignoresSafeArea(.container, edges: .top))
                .ignoresSafeArea(.container, edges: .top))
        let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 280, height: 600),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.contentView = host
        defer { window.close() }
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        func findCanvas(_ view: NSView) -> PlaybackLyricsCanvas? {
            if let canvas = view as? PlaybackLyricsCanvas { return canvas }
            return view.subviews.lazy.compactMap { findCanvas($0) }.first
        }
        let canvas = findCanvas(host)!
        defer { canvas.suspend() }
        let canvasTop = canvas.convert(NSPoint(x: 0, y: 0), to: nil).y
        let hostTop = host.convert(NSPoint(x: 0, y: host.isFlipped ? 0 : host.bounds.height), to: nil).y
        print("Titlebar geometry: canvas top \(canvasTop), host top \(hostTop), inset \(canvas.safeAreaInsets.top), bounds \(canvas.bounds)")
        if abs(canvasTop - hostTop) >= 1 {
            fatalError("Lyrics must draw into the titlebar instead of clipping at its safe-area boundary")
        }
        let inset = max(42, canvas.safeAreaInsets.top)
        let expectedAnchor = inset + (canvas.bounds.height - inset) * 0.025
        if abs(canvas.layer!.lyricCueLayers[1].position.y - expectedAnchor) >= 1 {
            fatalError("Extending the drawing area must preserve the current lyric's reading position")
        }
        let mask = canvas.layer!.mask as! CAGradientLayer
        require(abs(mask.locations![1].doubleValue * canvas.bounds.height - inset) < 0.1,
                "The inspector fade must end at the header inset")
        if canvas.layer!.lyricCueLayers[0].isHidden || canvas.layer!.lyricCueLayers[0].sublayers![1].opacity == 0 {
            fatalError("The previous lyric must stay visible with a soft upper blur")
        }
        print("PASS nested lyric hosting draws through the titlebar while preserving the reading anchor")
    }

    @MainActor private static func verifyIntroWaitingIndicator() throws {
        let document = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="6"><span begin="6" end="7">First lyric</span></p><p begin="9"><span begin="9" end="10">Next lyric</span></p></div></body></tt>
        """)
        let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 300, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 300, height: 400))
        window.contentView = canvas
        defer { canvas.suspend(); window.close() }
        var time = 0.2
        var sought: Double?
        func configure(playing: Bool = true, reduced: Bool = false) {
            canvas.configure(document: document, activeCue: document.activeCueIndex(at: time),
                scrollCue: document.scrollCueIndex(at: time, preDelay: PlaybackLyricsTiming.scrollPreDelay),
                canSeek: true, isPresented: true, reduceMotion: reduced, increasedContrast: false,
                seek: { sought = $0 }, playbackTime: { time }, isPlaying: playing)
            canvas.layoutSubtreeIfNeeded()
        }
        configure()
        let indicator = canvas.layer!.sublayers!.first { $0.name == "lyricsIntro" }!
        let first = canvas.layer!.lyricCueLayers[0]
        let readingPosition = indicator.position.y
        let waitingPosition = first.position.y
        require(!indicator.isHidden && indicator.sublayers?.count == 3
                && waitingPosition > readingPosition + 40 && document.cues.count == 2,
                "A timed intro must reserve a three-dot row without adding fake seekable lyrics")
        let initialOpacity = indicator.sublayers!.map(\.opacity)
        time = 3.0
        canvas.displayFrame(at: CACurrentMediaTime())
        require(indicator.sublayers!.map(\.opacity) != initialOpacity,
                "The three dots must brighten in sequence during playback")
        configure(playing: false)
        let pausedOpacity = indicator.sublayers!.map(\.opacity)
        canvas.displayFrame(at: CACurrentMediaTime() + 1)
        require(indicator.sublayers!.map(\.opacity) == pausedOpacity,
                "Pausing must freeze the intro indicator on the audio clock")
        time = 5.2
        configure()
        require(abs(first.position.y - waitingPosition) < 0.01 && indicator.opacity == 1,
                "The intro must retain its position until the final contraction and handoff")
        let start = CACurrentMediaTime()
        time = 5.5
        canvas.displayFrame(at: start)
        time = 5.525
        canvas.displayFrame(at: start + 0.025)
        require(first.position.y < waitingPosition && first.position.y > readingPosition,
                "The first lyric must start following when the dots leave")
        time = 5.65
        canvas.displayFrame(at: start + 0.15)
        require(first.position.y < waitingPosition && first.position.y > readingPosition
                && indicator.isHidden,
                "The first lyric must follow the dots' exit during the handoff")
        time = 6.1
        canvas.displayFrame(at: start + 0.6)
        require(indicator.isHidden && abs(first.position.y - readingPosition) < 0.01,
                "The first lyric must settle within the handoff travel time")
        time = 6.2
        canvas.displayFrame(at: start + 0.7)
        require(abs(first.position.y - readingPosition) < 0.01,
                "The first lyric must remain settled after the intro finishes")
        time = 1
        configure(reduced: true)
        require(!indicator.isHidden && indicator.sublayers!.allSatisfy { $0.affineTransform().isIdentity },
                "Seeking back must restore the intro, with static dots under reduced motion")
        require(canvas.activateCue(0) && sought == 6,
                "The intro must preserve the first lyric's original seek index and timestamp")

        let explicitIntro = PlaybackLyricsDocument("[00:00]\n[00:06]First lyric")
        time = 1
        canvas.configure(document: explicitIntro, activeCue: 0, scrollCue: 0,
            canSeek: false, isPresented: true, reduceMotion: false, increasedContrast: false,
            seek: { _ in }, playbackTime: { time }, isPlaying: true)
        canvas.layoutSubtreeIfNeeded()
        require(!indicator.isHidden && canvas.layer!.lyricCueLayers[0].sublayers!.first!.isHidden,
                "An explicit leading blank must reuse the animated dots without showing duplicate bullets")
        let immediate = PlaybackLyricsDocument("[00:00]Immediate lyric")
        time = 0
        canvas.configure(document: immediate, activeCue: 0, scrollCue: 0,
            canSeek: false, isPresented: true, reduceMotion: false, increasedContrast: false,
            seek: { _ in }, playbackTime: { time }, isPlaying: true)
        canvas.layoutSubtreeIfNeeded()
        require(indicator.isHidden && !canvas.layer!.lyricCueLayers[0].sublayers!.first!.isHidden,
                "A song that starts singing immediately must show its first lyric without an invented wait")
        print("PASS three-dot intro, voice-aligned handoff, pause, seek, explicit blanks and reduced motion")
    }

    @MainActor private static func verifyTTMLWordRendering(_ document: PlaybackLyricsDocument) throws {
        func maximumLift(_ text: NSAttributedString, in range: NSRange) -> CGFloat {
            (range.location..<NSMaxRange(range)).map {
                text.attribute(.baselineOffset, at: $0, effectiveRange: nil) as? CGFloat ?? 0
            }.max() ?? 0
        }
        let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 340, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 340, height: 500))
        window.contentView = canvas
        var time = 9.7
        canvas.configure(document: document, activeCue: 0, scrollCue: 0,
            canSeek: false, isPresented: true, reduceMotion: false, increasedContrast: false,
            seek: { _ in }, playbackTime: { time }, isPlaying: true)
        canvas.layoutSubtreeIfNeeded()
        canvas.displayFrame(at: CACurrentMediaTime())
        defer { canvas.suspend(); window.close() }

        guard let rendered = (canvas.layer?.lyricCueLayers.first?.sublayers?.first as? CATextLayer)?.string as? NSAttributedString else {
            fatalError("TTML lyrics must render as timed attributed text")
        }
        require(!rendered.string.contains("hold me"),
                "Parenthetical lyrics must reserve no text canvas before pre-roll")

        time = 10.9
        canvas.displayFrame(at: CACurrentMediaTime() + 0.02)
        guard let rendered = (canvas.layer?.lyricCueLayers.first?.sublayers?.first as? CATextLayer)?.string as? NSAttributedString else {
            fatalError("TTML lyrics must render as timed attributed text")
        }
        let subtitleRange = (rendered.string as NSString).range(of: "hold me")
        let subtitleColor = rendered.attribute(.foregroundColor, at: subtitleRange.location, effectiveRange: nil) as? NSColor
        require((subtitleColor?.alphaComponent ?? 1) > 0 && (subtitleColor?.alphaComponent ?? 1) < 0.5,
                "The subtitle must appear dimly with the main lyric before its own timing")
        let initialLayout = rendered.string
        let textLayer = canvas.layer!.lyricCueLayers.first!.sublayers!.first as! LyricsTextLayer
        let initialLines = textLayer.lyricLayout!.lines
        let initialKissRange = (initialLayout as NSString).range(of: "Kiss")
        let initialKissLine = initialLines.first { NSLocationInRange(initialKissRange.location, $0.range) }
        require(initialKissLine != nil, "English lyrics must be present in the measured layout")

        time = 12.2
        canvas.displayFrame(at: CACurrentMediaTime() + 0.04)
        guard let lifting = (canvas.layer?.lyricCueLayers.first?.sublayers?.first as? CATextLayer)?.string as? NSAttributedString else {
            fatalError("Timed lyrics must render their pre-glow lift")
        }
        let liftingRange = (lifting.string as NSString).range(of: "lasting")
        let liftingFirst = lifting.attribute(.baselineOffset, at: liftingRange.location, effectiveRange: nil) as? CGFloat ?? 0
        let liftingLast = lifting.attribute(.baselineOffset, at: NSMaxRange(liftingRange) - 1, effectiveRange: nil) as? CGFloat ?? 0
        require(liftingFirst > liftingLast
                && lifting.attribute(.shadow, at: liftingRange.location, effectiveRange: nil) is NSShadow,
                "A sustained word must keep its ordered lift while the prepared whole-word halo is visible")

        time = 13
        canvas.displayFrame(at: CACurrentMediaTime() + 0.05)
        guard let rendered = (canvas.layer?.lyricCueLayers.first?.sublayers?.first as? CATextLayer)?.string as? NSAttributedString else {
            fatalError("Active TTML lyrics must render as timed attributed text")
        }
        require(rendered.string.contains("\n") && rendered.string.contains("hold me")
                && !rendered.string.hasPrefix("(hold me)"),
                "Parenthetical TTML text must render as a secondary line")
        require(rendered.string == initialLayout && textLayer.lyricLayout!.lines == initialLines,
                "Word animation must keep the measured line ranges and baselines fixed")
        let longWord = (rendered.string as NSString).range(of: "lasting")
        let lastOffset = rendered.attribute(.baselineOffset, at: NSMaxRange(longWord) - 1, effectiveRange: nil) as? CGFloat ?? 0
        require(maximumLift(rendered, in: longWord) > lastOffset
                && rendered.attribute(.shadow, at: longWord.location, effectiveRange: nil) is NSShadow,
                "The sustained word must glow as one unit while its later characters continue lifting")
        let activeSubtitleColor = rendered.attribute(.foregroundColor, at: subtitleRange.location, effectiveRange: nil) as? NSColor
        let activeSubtitleOffset = rendered.attribute(.baselineOffset, at: subtitleRange.location, effectiveRange: nil) as? CGFloat ?? 0
        let subtitleBright = rendered.attribute(NSAttributedString.Key("SpatialLyricsBright"),
            at: subtitleRange.location, effectiveRange: nil) as? NSColor
        let subtitleSweep = rendered.attribute(NSAttributedString.Key("SpatialLyricsSweep"),
            at: subtitleRange.location, effectiveRange: nil) as? Double ?? 0
        require((activeSubtitleColor?.alphaComponent ?? 0) > 0
                && (subtitleBright?.alphaComponent ?? 0) > 0.6
                && subtitleSweep > 0.8 && maximumLift(rendered, in: subtitleRange) > 1.2
                && maximumLift(rendered, in: subtitleRange) <= 1.3,
                "Parenthetical lyrics must use the same continuous brush and upward character motion")
        let mainFont = rendered.attribute(.font, at: longWord.location, effectiveRange: nil) as! NSFont
        let subtitleFont = rendered.attribute(.font, at: subtitleRange.location, effectiveRange: nil) as! NSFont
        let traits = NSFontManager.shared
        require(mainFont.familyName == subtitleFont.familyName
                && traits.weight(of: mainFont) == traits.weight(of: subtitleFont),
                "Parenthetical lyrics must share the main lyric's font family and weight")
        let variations = CTFontCopyVariation(mainFont) as? [NSNumber: NSNumber]
        require(variations?[NSNumber(value: 2_003_265_652)]?.doubleValue == 720,
                "English lyrics must use the lighter 720 weight")
        let cjkFont = rendered.attribute(.font, at: 0, effectiveRange: nil) as! NSFont
        let cjkVariations = CTFontCopyVariation(cjkFont) as? [NSNumber: NSNumber]
        require(cjkVariations?[NSNumber(value: 2_003_265_652)]?.doubleValue == 780,
                "CJK lyrics must preserve their existing weight")
        let subtitleLine = initialLines.first { NSLocationInRange(subtitleRange.location, $0.range) }!
        let mainLine = initialLines.last { NSMaxRange($0.range) <= subtitleRange.location }!
        let subtitleBaselineGap = subtitleLine.baseline - mainLine.baseline
        let subtitleInkGap = subtitleBaselineGap - subtitleFont.ascender - abs(mainFont.descender)
        require(subtitleInkGap >= 7 && subtitleInkGap < 8,
                "The subtitle must preserve a 4 pt paragraph gap plus 3 pt line spacing below the main lyric's descenders (actual \(subtitleInkGap))")

        time = 13.2
        canvas.displayFrame(at: CACurrentMediaTime() + 0.06)
        guard let retracting = (canvas.layer?.lyricCueLayers.first?.sublayers?.first as? CATextLayer)?.string as? NSAttributedString else {
            fatalError("Completed subtitles must render their return motion")
        }
        let retractingSubtitleOffset = retracting.attribute(.baselineOffset, at: subtitleRange.location, effectiveRange: nil) as? CGFloat ?? 0
        let retractingSubtitleColor = retracting.attribute(.foregroundColor, at: subtitleRange.location, effectiveRange: nil) as? NSColor
        let retractingMainOffset = maximumLift(retracting, in: longWord)
        require(retractingSubtitleOffset > activeSubtitleOffset && (retractingSubtitleColor?.alphaComponent ?? 1) < 0.6
                && retractingMainOffset > 0.5,
                "The subtitle must retract while the main lyric retains its upward lift")
        time = 13.75
        canvas.displayFrame(at: CACurrentMediaTime() + 0.07)
        let quicklyReturned = textLayer.string as! NSAttributedString
        require(!quicklyReturned.string.contains("hold me"),
                "The parenthetical must release its canvas after its voice and exit finish")

        time = 14.05
        canvas.displayFrame(at: CACurrentMediaTime() + 0.08)
        let glowingWord = textLayer.string as! NSAttributedString
        require((longWord.location..<NSMaxRange(longWord)).allSatisfy {
            glowingWord.attribute(.shadow, at: $0, effectiveRange: nil) is NSShadow
        } && (glowingWord.attribute(.baselineOffset, at: longWord.location, effectiveRange: nil) as? CGFloat ?? 0) > 1.2
            && (glowingWord.attribute(.baselineOffset, at: NSMaxRange(longWord) - 1, effectiveRange: nil) as? CGFloat ?? 0) <= 1.3,
                "The held word must retain its completed lift during the shared glow tail")

        time = 14.4
        canvas.displayFrame(at: CACurrentMediaTime() + 0.08)
        guard let returningMain = (canvas.layer?.lyricCueLayers.first?.sublayers?.first as? CATextLayer)?.string as? NSAttributedString else {
            fatalError("The main lyric must remain rendered after settling")
        }
        let returningMainOffset = returningMain.attribute(.baselineOffset, at: longWord.location, effectiveRange: nil) as? CGFloat ?? 0
        require(abs(returningMainOffset - 1.3) < 0.01,
                "The held lyric must settle back after the subtitle retracts")

        time = 14.5
        canvas.displayFrame(at: CACurrentMediaTime() + 0.1)
        guard let completed = (canvas.layer?.lyricCueLayers.first?.sublayers?.first as? CATextLayer)?.string as? NSAttributedString else {
            fatalError("Completed TTML words must remain rendered")
        }
        let completedWord = (completed.string as NSString).range(of: "lasting")
        require(abs((completed.attribute(.baselineOffset, at: completedWord.location, effectiveRange: nil) as? CGFloat ?? 0) - 1.3) < 0.01
                && completed.attribute(.shadow, at: completedWord.location, effectiveRange: nil) == nil,
                "After the halo fades, the held lyric must align with the other sung words")
        require(!completed.string.contains("hold me"),
                "The completed subtitle must leave no empty canvas")
    }

    @MainActor private static func verifyTrailingParentheticalEntrance() throws {
        let document = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1"><span begin="1" end="2">Main lyric</span> <span begin="2" end="3.5">(echo)</span></p><p begin="5"><span begin="5" end="5.5">（before）</span> <span begin="5.5" end="6">Main</span></p><p begin="7"><span begin="7" end="8">Main</span> <span begin="8" end="9">（after）</span></p></div></body></tt>
        """)
        require(document.cues[0].subtitleFollowsMain && !document.cues[1].subtitleFollowsMain
                && document.cues[1].subtitle == "before" && document.cues[2].text == "Main" && document.cues[3].subtitleFollowsMain,
                "Both parenthesis styles must retain whether they followed the main lyric")
        let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 300, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 300, height: 400))
        window.contentView = canvas
        var time = 0.465
        canvas.configure(document: document, activeCue: 0, scrollCue: 0, canSeek: false,
            isPresented: true, reduceMotion: false, increasedContrast: false, seek: { _ in },
            playbackTime: { time }, isPlaying: true)
        canvas.layoutSubtreeIfNeeded()
        defer { canvas.suspend(); window.close() }
        let layer = canvas.layer!.lyricCueLayers.first!.sublayers!.first as! LyricsTextLayer
        let lines = layer.lyricLayout!.lines
        let source = layer.string as! NSAttributedString
        let echo = (source.string as NSString).range(of: "echo")
        func sample(_ next: Double) -> (alpha: CGFloat, rise: CGFloat) {
            time = next
            canvas.displayFrame(at: CACurrentMediaTime())
            let text = layer.string as! NSAttributedString
            require(text.string == source.string && layer.lyricLayout!.lines == lines,
                    "The sliding entrance must keep all line ranges and baselines fixed")
            return ((text.attribute(.foregroundColor, at: echo.location, effectiveRange: nil) as! NSColor).alphaComponent,
                    text.attribute(.baselineOffset, at: echo.location, effectiveRange: nil) as? CGFloat ?? 0)
        }
        require(sample(0.465).alpha < 0.0001, "The parenthetical entrance must start transparent at pre-roll")
        let beginning = sample(0.465)
        let early = sample(0.525)
        let middle = sample(0.585)
        let settled = sample(0.81)
        require(beginning.alpha < 0.0001 && beginning.rise > 0
                && early.alpha > 0 && early.alpha < middle.alpha && middle.alpha < settled.alpha
                && beginning.rise > early.rise && early.rise > middle.rise
                && middle.rise > settled.rise && abs(settled.rise) < 0.001,
                "Trailing parentheses must slide downward from the main baseline while fading into their secondary line")
        let mainLine = lines.first!
        let echoLine = lines.first { NSLocationInRange(echo.location, $0.range) }!
        require(beginning.rise < echoLine.baseline - mainLine.baseline,
                "The subtitle entrance must use a short lift within its own line")
        require(sample(2.3).rise > 0, "After entering, the parenthetical must still float at its own line timing")
        require(sample(3.65).alpha > 0, "Completed backing vocals stay readable until the next handoff")
        time = 0.525
        canvas.configure(document: document, activeCue: 0, scrollCue: 0, canSeek: false,
            isPresented: true, reduceMotion: true, increasedContrast: false, seek: { _ in },
            playbackTime: { time }, isPlaying: true)
        let reduced = sample(time)
        require(abs(reduced.alpha - settled.alpha) < 0.001 && reduced.rise == 0,
                "Reduced motion must show the parenthetical in place without a slide")
        print("PASS trailing parentheses slide down from the main lyric and fade in without reflow")
    }

    @MainActor private static func verifyReferenceTypography() throws {
        let phrase = "Damn, I really make it look easy"
        let text = NSAttributedString(string: phrase, attributes: [
            .font: PlaybackLyricsTypography.font(for: 260)
        ])
        let layout = LyricsTextLayout(text: text, width: 260 - 48)
        require(layout.lines.count == 2
                && (phrase as NSString).substring(with: layout.lines[0].range)
                    .trimmingCharacters(in: .whitespaces) == "Damn, I really make",
                "At the reference inspector width, make must stay on the first line")
        require(PlaybackLyricsTypography.fontSize(for: 260) < 23,
                "The reference type size must avoid the larger old wrapping")
        print("PASS reference typography keeps Damn, I really make on the first line")
    }

    @MainActor private static func verifyLineLiftAndBrush() throws {
        let document = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1"><span begin="1" end="1.3">Damn,</span> <span begin="1.3" end="1.5">I</span> <span begin="1.5" end="2">really</span> <span begin="2.2" end="2.5">make</span> <span begin="2.5" end="2.65">it</span> <span begin="2.65" end="2.95">look</span> <span begin="3" end="3.4">ea</span><span begin="3.4" end="6">sy</span></p></div></body></tt>
        """)
        let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 240, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 240, height: 400))
        window.contentView = canvas
        var time = 1.0
        canvas.configure(document: document, activeCue: 0, scrollCue: 0, canSeek: false,
            isPresented: true, reduceMotion: false, increasedContrast: false, seek: { _ in },
            playbackTime: { time }, isPlaying: true)
        canvas.layoutSubtreeIfNeeded()
        let textLayer = canvas.layer!.lyricCueLayers.first!.sublayers!.first as! LyricsTextLayer
        defer { canvas.suspend(); window.close() }
        func sample(_ next: Double) -> NSAttributedString {
            time = next
            canvas.displayFrame(at: CACurrentMediaTime())
            return textLayer.string as! NSAttributedString
        }
        func lift(_ text: NSAttributedString, at location: Int) -> CGFloat {
            text.attribute(.baselineOffset, at: location, effectiveRange: nil) as? CGFloat ?? 0
        }
        let source = document.cues[0].text as NSString
        let damn = source.range(of: "Damn,")
        let really = source.range(of: "really")
        let make = source.range(of: "make")
        let easy = source.range(of: "easy")
        let layout = textLayer.lyricLayout!.lines
        require(layout.count == 2 && NSLocationInRange(really.location, layout[0].range)
                && NSLocationInRange(make.location, layout[1].range), "The fixture must wrap between really and make")
        let halfway = sample(1.65)
        require(abs(lift(halfway, at: damn.location) - 1.3) < 0.01
                && lift(halfway, at: damn.location) >= lift(halfway, at: really.location)
                && lift(halfway, at: really.location) > lift(halfway, at: NSMaxRange(really) - 1)
                && lift(halfway, at: make.location) == 0 && lift(halfway, at: easy.location) == 0,
                "Completed characters must stay raised, the brush must lift current characters, and future words must stay still")
        let beforeReally = sample(1.49)
        require(lift(beforeReally, at: really.location) == 0
                && lift(beforeReally, at: damn.location) == 1.3,
                "Future characters must not lift before the highlight reaches their word")
        let later = sample(1.96)
        require(lift(later, at: damn.location) == lift(halfway, at: damn.location)
                && lift(later, at: NSMaxRange(really) - 1) > lift(halfway, at: NSMaxRange(really) - 1),
                "Completed characters must hold their height while later characters rise with their highlight")
        let phraseOverlap = sample(1.35)
        let i = source.range(of: " I ").location + 1
        require(lift(phraseOverlap, at: NSMaxRange(damn) - 1) > 1
                && lift(phraseOverlap, at: NSMaxRange(damn) - 1) < 1.3
                && lift(phraseOverlap, at: i) > 0,
                "The next ordinary phrase must start rising before the previous phrase's wave settles")
        let atPhraseBoundary = sample(2)
        let finished = sample(2.15)
        require(lift(atPhraseBoundary, at: NSMaxRange(really) - 1) < 1.3
                && abs(lift(finished, at: NSMaxRange(really) - 1) - 1.3) < 0.01,
                "The phrase rise must flow through the next entrance before settling at the shared baseline")
        let liftingWord = sample(3.12)
        require(lift(liftingWord, at: easy.location) > lift(liftingWord, at: NSMaxRange(easy) - 1)
                && liftingWord.attribute(.shadow, at: easy.location, effectiveRange: nil) is NSShadow,
                "The first character's lift and the held-word glow must start together")
        let overlapping = sample(4.10)
        let wordPeak = sample(4.4)
        let peakLifts = (easy.location..<NSMaxRange(easy)).map { lift(wordPeak, at: $0) }
        require(peakLifts.allSatisfy { $0 >= 0 && $0 <= 1.3 }
                && peakLifts.first! > peakLifts.last!,
                "The held-word rise must travel in character order without a large bounce")
        let wordReturn = sample(6.4)
        let returnLifts = (easy.location..<NSMaxRange(easy)).map { lift(wordReturn, at: $0) }
        require(returnLifts.allSatisfy { $0 >= 1.2 && $0 <= 1.3 }
                && returnLifts.max()! - returnLifts.min()! < 0.1,
                "All letters must finish at the shared raised baseline")
        require((really.location..<NSMaxRange(really)).allSatisfy {
            lift(halfway, at: $0) > 0 && lift(halfway, at: $0) < 1.3
        } && lift(halfway, at: really.location) - lift(halfway, at: NSMaxRange(really) - 1) < 0.5,
                "Ordinary phrases need a broad overlapping wave, not isolated letter impulses")
        let emphasisKey = NSAttributedString.Key("SpatialLyricsEmphasis")
        let sizePeak = sample(4.26)
        let sizeReleased = sample(6.4)
        let look = (sizeReleased.string as NSString).range(of: "look")
        require((sizePeak.attribute(emphasisKey, at: easy.location, effectiveRange: nil) as? Double ?? 1) > 1.025
                && (easy.location..<NSMaxRange(easy)).allSatisfy {
                    (sizeReleased.attribute(emphasisKey, at: $0, effectiveRange: nil) as? Double ?? 0) == 1
                        && lift(sizeReleased, at: $0) == lift(sizeReleased, at: look.location)
                        && (sizeReleased.attribute(NSAttributedString.Key("SpatialLyricsHorizontalOffset"), at: $0,
                            effectiveRange: nil) as? CGFloat ?? 0) == 0
                }, "Glowing glyphs must return to normal size and the exact baseline of the preceding sung word")
        let sweepKey = NSAttributedString.Key("SpatialLyricsSweep")
        let sweepRangeKey = NSAttributedString.Key("SpatialLyricsSweepRange")
        for position in easy.location..<NSMaxRange(easy) {
            require((overlapping.attribute(sweepRangeKey, at: position, effectiveRange: nil) as? NSValue)?.rangeValue == easy
                    && (overlapping.attribute(sweepKey, at: position, effectiveRange: nil) as? Double)
                        == (overlapping.attribute(sweepKey, at: easy.location, effectiveRange: nil) as? Double),
                    "Split syllables must share one continuous brush edge across their entire lexical word")
        }
        let beforeSyllable = sample(3.399)
        let afterSyllable = sample(3.401)
        let edgeBefore = beforeSyllable.attribute(sweepKey, at: easy.location, effectiveRange: nil) as! Double
        let edgeAfter = afterSyllable.attribute(sweepKey, at: easy.location + 2, effectiveRange: nil) as! Double
        require(edgeBefore > 0 && edgeAfter < 1 && edgeAfter >= edgeBefore && edgeAfter - edgeBefore < 0.005,
                "The shared brush must cross a split-syllable boundary without restarting or flashing a whole letter")
        let glowEarly = sample(2.75)
        let glowOnset = sample(3)
        require((easy.location..<NSMaxRange(easy)).allSatisfy {
            glowEarly.attribute(.shadow, at: $0, effectiveRange: nil) == nil
                && glowOnset.attribute(.shadow, at: $0, effectiveRange: nil) == nil
        }, "Held-word glow must be absent before the first character starts moving")
        let glowing = sample(4.8)
        let glowLate = sample(6.2)
        require((easy.location..<NSMaxRange(easy)).allSatisfy {
            glowing.attribute(.shadow, at: $0, effectiveRange: nil) is NSShadow
        }, "The whole word must glow together before its slow final syllable finishes")
        let glowAlphaEarly = ((glowEarly.attribute(.shadow, at: easy.location, effectiveRange: nil) as? NSShadow)?
            .shadowColor?.alphaComponent ?? 0)
        let glowAlpha = ((glowing.attribute(.shadow, at: easy.location, effectiveRange: nil) as? NSShadow)?
            .shadowColor?.alphaComponent ?? 0)
        let glowAlphaLate = ((glowLate.attribute(.shadow, at: easy.location, effectiveRange: nil) as? NSShadow)?
            .shadowColor?.alphaComponent ?? 0)
        require(glowAlphaEarly < glowAlpha && glowAlphaLate < glowAlpha,
                "The synchronized whole-word glow must fade in and fade out smoothly")
        let glow = sizePeak.attribute(.shadow, at: easy.location, effectiveRange: nil) as! NSShadow
        require(glow.shadowBlurRadius == 3 && glow.shadowOffset.height == 0
                && (glow.shadowColor?.alphaComponent ?? 0) > 0.35
                && (glow.shadowColor?.alphaComponent ?? 0) <= 0.36,
                "The held word must retain a centered inner glow with the softer opacity")
        require(textLayer.lyricLayout!.lines == layout, "All animation stages must preserve line order and wrapping")

        func brushPixels(_ next: Double) -> [UInt8] {
            let text = NSMutableAttributedString(attributedString: sample(next))
            // Isolate the moving brightness mask from subpixel lift changes.
            text.addAttribute(.baselineOffset, value: 0, range: NSRange(location: 0, length: text.length))
            textLayer.string = text
            let context = CGContext(data: nil, width: 680, height: Int(textLayer.bounds.height * 2),
                bitsPerComponent: 8, bytesPerRow: 680 * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.translateBy(x: 0, y: textLayer.bounds.height * 2)
            context.scaleBy(x: 2, y: -2)
            textLayer.draw(in: context)
            return Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self),
                count: context.bytesPerRow * context.height))
        }
        let beforeSweep = brushPixels(1.6)
        let afterSweep = brushPixels(1.61)
        require(beforeSweep != afterSweep, "The brush must visibly advance between character boundaries")

        // A held word must not move completed or future characters around it.
        let interiorGlow = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1"><span begin="1" end="2">aa</span> <span begin="2" end="5">held</span> <span begin="5" end="6">zz</span> <span begin="6" end="6.5">(one</span> <span begin="6.5" end="7.5">two)</span></p></div></body></tt>
        """)
        canvas.configure(document: interiorGlow, activeCue: 0, scrollCue: 0, canSeek: false,
            isPresented: true, reduceMotion: false, increasedContrast: false, seek: { _ in },
            playbackTime: { time }, isPlaying: true)
        canvas.layoutSubtreeIfNeeded()
        let heldLayer = canvas.layer!.lyricCueLayers.first!.sublayers!.first as! LyricsTextLayer
        func heldSample(_ next: Double) -> NSAttributedString {
            time = next
            canvas.displayFrame(at: CACurrentMediaTime())
            return heldLayer.string as! NSAttributedString
        }
        let glowBeginning = heldSample(2.3)
        let glowEnding = heldSample(4.8)
        let zz = (glowBeginning.string as NSString).range(of: "zz")
        require(abs(lift(glowBeginning, at: 0) - lift(glowEnding, at: 0)) < 0.001
                && abs(lift(glowBeginning, at: zz.location) - lift(glowEnding, at: zz.location)) < 0.001,
                "During an interior held word, completed characters must hold and upcoming characters must stay still")
        let beforeHeld = heldSample(1.8)
        require(lift(beforeHeld, at: 0) > 0.15,
                "A long held word must not stretch the ordinary characters' lift duration")
        let sub = heldSample(6.75)
        let one = (sub.string as NSString).range(of: "one")
        let two = (sub.string as NSString).range(of: "two")
        require(lift(sub, at: one.location) == 1.3
                && lift(sub, at: two.location) > lift(sub, at: two.location + 1)
                && lift(sub, at: two.location) < 1.3
                && lift(sub, at: two.location + 1) > 0
                && lift(sub, at: two.location + 1) < 1.3
                && lift(sub, at: two.location + 1) > lift(sub, at: NSMaxRange(two) - 1)
                && (sub.attribute(NSAttributedString.Key("SpatialLyricsSweep"), at: two.location,
                                  effectiveRange: nil) as? Double ?? 0) > 0,
                "Parenthetical phrases must use the same soft overlapping lift")
        print("PASS continuous phrase brush and overlapping soft lift; completed letters stay raised and future words stay still")
    }

    @MainActor private static func verifyLyricsAppearanceAndActivation() throws {
        let document = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1"><span begin="1" end="2">Ready</span></p><p begin="3"><span begin="3" end="3.5">Al</span><span begin="3.5" end="4">most</span> <span begin="4" end="4.8">there</span></p></div></body></tt>
        """)
        let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 300, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 300, height: 400))
        window.contentView = canvas
        canvas.appearance = NSAppearance(named: .aqua)
        var time = 2.4
        func configure(_ active: Int) {
            canvas.configure(document: document, activeCue: active, scrollCue: 1, canSeek: false,
                isPresented: true, reduceMotion: false, increasedContrast: false, seek: { _ in },
                playbackTime: { time }, isPlaying: true)
            canvas.layoutSubtreeIfNeeded()
            canvas.displayFrame(at: CACurrentMediaTime())
        }
        configure(0)
        defer { canvas.suspend(); window.close() }
        let next = canvas.layer!.lyricCueLayers[1].sublayers!.first as! LyricsTextLayer
        let waiting = next.string as! NSAttributedString
        let waitingColor = waiting.attribute(.foregroundColor, at: 0, effectiveRange: nil) as! NSColor
        let waitingBrightness = waitingColor.alphaComponent * CGFloat(canvas.layer!.lyricCueLayers[1].opacity)
        require(waitingColor.redComponent < 0.3, "Light mode must use gray-black text, including pre-rolled lyrics")
        time = 3
        configure(1)
        let beginning = next.string as! NSAttributedString
        let beginningColor = beginning.attribute(.foregroundColor, at: 0, effectiveRange: nil) as! NSColor
        require(waitingColor.redComponent == beginningColor.redComponent
                && abs(beginningColor.alphaComponent * CGFloat(canvas.layer!.lyricCueLayers[1].opacity)
                    - waitingBrightness) < 0.001,
                "Activating a pre-rolled cue must preserve the composed unsung brightness during the row fade")
        require((beginning.attribute(.font, at: 0, effectiveRange: nil) as! NSFont).pointSize < 30,
                "The lyric font must be slightly smaller at the inspector width")
        time = 4.5
        configure(1)
        let ordinary = next.string as! NSAttributedString
        require((0..<ordinary.length).allSatisfy { ordinary.attribute(.shadow, at: $0, effectiveRange: nil) == nil },
                "A phrase's combined duration must not turn several short syllables into a sustained-word glow")
        canvas.appearance = NSAppearance(named: .darkAqua)
        canvas.layoutSubtreeIfNeeded()
        canvas.displayFrame(at: CACurrentMediaTime())
        let dark = next.string as! NSAttributedString
        let darkColor = dark.attribute(.foregroundColor, at: 0, effectiveRange: nil) as! NSColor
        require(darkColor.redComponent > 0.8, "Changing appearance must recolor animated and cached lyrics")

        // A visual wrap must preserve the phrase clock and its soft wave,
        // rather than restarting letter-sized animations on each line.
        let wrapped = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1"><span begin="1" end="2.8">가나다라마바사아자차카타파하가나다라마바사아자차카타파하</span></p></div></body></tt>
        """)
        time = 1
        canvas.configure(document: wrapped, activeCue: 0, scrollCue: 0, canSeek: false,
            isPresented: true, reduceMotion: false, increasedContrast: false, seek: { _ in },
            playbackTime: { time }, isPlaying: true)
        canvas.layoutSubtreeIfNeeded()
        let layer = canvas.layer!.lyricCueLayers.first!.sublayers!.first as! LyricsTextLayer
        let lines = layer.lyricLayout!.lines
        require(lines.count > 1, "The character-timing fixture must span several visual lines")
        let count = wrapped.cues[0].text.count
        time = 1 + 1.8 * Double(NSMaxRange(lines[0].range)) / Double(count)
        canvas.displayFrame(at: CACurrentMediaTime())
        let text = layer.string as! NSAttributedString
        let firstRise = text.attribute(.baselineOffset, at: 0, effectiveRange: nil) as? CGFloat ?? 0
        let nextRise = text.attribute(.baselineOffset, at: lines[1].range.location, effectiveRange: nil) as? CGFloat ?? 0
        require(firstRise > nextRise && firstRise > 0 && firstRise < 1.5 && nextRise >= 0
                && layer.lyricLayout!.lines == lines,
                "A phrase crossing a visual wrap must retain its overlapping wave and fixed layout")
        require((0..<text.length).allSatisfy { text.attribute(.shadow, at: $0, effectiveRange: nil) == nil },
                "A normal span shorter than the sustained-note threshold must never glow")
        let mixedScripts = PlaybackLyricsDocument("[00:01.00]Hello 한글 日本語 中文")
        time = 1
        canvas.configure(document: mixedScripts, activeCue: 0, scrollCue: 0, canSeek: false,
            isPresented: true, reduceMotion: false, increasedContrast: false, seek: { _ in },
            playbackTime: { time }, isPlaying: true)
        canvas.layoutSubtreeIfNeeded()
        canvas.displayFrame(at: CACurrentMediaTime())
        let mixedLayer = canvas.layer!.lyricCueLayers.first!.sublayers!.first as! LyricsTextLayer
        let mixedText = mixedLayer.string as! NSAttributedString
        let latin = (mixedText.string as NSString).range(of: "Hello")
        let korean = (mixedText.string as NSString).range(of: "한글")
        let japanese = (mixedText.string as NSString).range(of: "日本語")
        let latinSize = (mixedText.attribute(.font, at: latin.location, effectiveRange: nil) as! NSFont).pointSize
        for range in [korean, japanese, (mixedText.string as NSString).range(of: "中文")] {
            let size = (mixedText.attribute(.font, at: range.location, effectiveRange: nil) as! NSFont).pointSize
            require(abs(size - latinSize - 1) < 0.01,
                    "CJK fallback glyphs must be one point larger than Latin lyrics")
        }
        print("PASS light/dark lyric colors, stable cue activation, sustained-note-only glow and phrase clocks across visual wraps")
    }

    @MainActor private static func verifySequentialRowFollow() throws {
        let document = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
        <p begin="0"><span begin="0" end="0.9">Older</span></p>
        <p begin="1"><span begin="1" end="2.9">Before</span></p>
        <p begin="3"><span begin="3" end="4.8">After</span></p>
        <p begin="6"><span begin="6" end="7">Following one</span></p>
        <p begin="8"><span begin="8" end="9">Following two</span></p>
        <p begin="10"><span begin="10" end="11">Following three</span></p>
        <p begin="12"><span begin="12" end="13">Following four</span></p>
        </div></body></tt>
        """)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 900),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 340, height: 900))
        window.contentView = canvas
        defer { canvas.suspend(); window.close() }
        var time = 1.8
        canvas.configure(document: document, activeCue: 1, scrollCue: 2, canSeek: false,
            isPresented: true, reduceMotion: false, increasedContrast: false,
            seek: { _ in }, playbackTime: { time }, isPlaying: true)
        canvas.layoutSubtreeIfNeeded()
        let rows = canvas.layer!.lyricCueLayers
        let initial = rows.map { $0.position.y }
        let travel = initial[2] - initial[1]
        let start = CACurrentMediaTime()
        time = 2.464
        canvas.displayFrame(at: start)
        require(zip(rows, initial).allSatisfy { abs($0.0.position.y - $0.1) < 0.01 })
        var starts = [Int?](repeating: nil, count: rows.count)
        var finishes = [Int?](repeating: nil, count: rows.count)
        for frame in 0...900 {
            let elapsed = Double(frame) / 1000
            time = 2.465 + elapsed
            canvas.displayFrame(at: start + 0.001 + elapsed)
            for index in rows.indices {
                if starts[index] == nil && initial[index] - rows[index].position.y > 0.00001 {
                    starts[index] = frame
                }
                if finishes[index] == nil && abs(rows[index].position.y - (initial[index] - travel)) < 0.00001 {
                    finishes[index] = frame
                }
                if frame == 500 && index == 3 {
                    require(rows[index].position.y > initial[index] - travel + 0.01,
                            "Lower rows must still be following when the reading row lands, without compressed catch-up")
                }
                if index > 0 {
                    let gap = rows[index].position.y - rows[index - 1].position.y
                    let initialGap = initial[index] - initial[index - 1]
                    require(gap >= initialGap - 0.01 && gap <= initialGap + travel * 0.30,
                            "Staggered lyric rows must follow closely without opening large gaps")
                }
            }
        }
        let visibleStarts = rows.indices.filter {
            initial[$0] + rows[$0].bounds.height > 0 && initial[$0] < canvas.bounds.height
        }.map { starts[$0] }
        require(visibleStarts.allSatisfy { $0 != nil }
                && visibleStarts.count >= 3 && visibleStarts[0] == visibleStarts[1]
                && zip(visibleStarts.dropFirst(), visibleStarts.dropFirst(2)).allSatisfy { $0! < $1! },
                "History must leave with the outgoing row, then following rows start in order; starts: \(starts)")
        let visibleFinishes = rows.indices.filter {
            initial[$0] + rows[$0].bounds.height > 0 && initial[$0] < canvas.bounds.height
        }.map { finishes[$0] }
        require(visibleFinishes.allSatisfy { $0 != nil }
                && visibleFinishes.count >= 3 && visibleFinishes[0] == visibleFinishes[1]
                && zip(visibleFinishes.dropFirst(), visibleFinishes.dropFirst(2)).allSatisfy { $0! < $1! },
                "History must settle together, then following rows land in sequence, preserving their individual travel times")
        require(zip(rows, initial).allSatisfy { abs($0.0.position.y - ($0.1 - travel)) < 0.01 },
                "All following lyric rows must restore their final spacing")
        print("PASS lyric rows start and land in sequence, with equal travel times and compact spacing")
    }

    @MainActor private static func verifyReferenceHandoff() throws {
        let document = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="0"><span begin="0" end="0.9">Older</span></p><p begin="1"><span begin="1" end="3.4">Before</span></p><p begin="3"><span begin="3" end="4.8">明日を待っている</span></p><p begin="5"><span begin="5" end="6">Next</span></p></div></body></tt>
        """)
        let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 340, height: 500),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 340, height: 500))
        window.contentView = canvas
        var time = 1.8
        func configure(_ scroll: Int, active: Int = 1) {
            canvas.configure(document: document, activeCue: active, scrollCue: scroll, canSeek: false,
                isPresented: true, reduceMotion: false, increasedContrast: false, seek: { _ in },
                playbackTime: { time }, isPlaying: true)
            canvas.layoutSubtreeIfNeeded()
        }
        defer { canvas.suspend(); window.close() }
        configure(1)
        let rows = canvas.layer!.lyricCueLayers
        let next = rows[2].sublayers!.first as! LyricsTextLayer
        let originalLines = next.lyricLayout!.lines
        func baseBrightness() -> CGFloat {
            let text = next.string as! NSAttributedString
            let color = text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as! NSColor
            return color.alphaComponent * CGFloat(rows[2].opacity)
        }
        canvas.displayFrame(at: CACurrentMediaTime() + 0.5)
        canvas.displayFrame(at: CACurrentMediaTime())
        require(abs(baseBrightness() - 0.48) < 0.001,
                "Upcoming word-timed lyrics must stay readable without multiplying two dimming factors")
        let anchor = rows[1].position.y
        let oldSpacing = rows[1].position.y - rows[0].position.y
        let upcomingY = rows[2].position.y
        time = 2.465
        configure(2)
        let start = CACurrentMediaTime()
        let context = CGContext(data: nil, width: Int(next.bounds.width * 2), height: Int(next.bounds.height * 2),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.translateBy(x: 0, y: next.bounds.height * 2)
        context.scaleBy(x: 2, y: -2)
        var costs: [Double] = []
        var positions: [CGFloat] = []
        for frame in 0...216 {
            let offset = Double(frame) / 120
            time = 2.465 + offset
            let begin = CACurrentMediaTime()
            canvas.displayFrame(at: start + offset)
            context.clear(next.bounds)
            next.draw(in: context)
            let sharpPixels = frame == 120 ? Data(bytes: context.data!, count: context.bytesPerRow * context.height) : nil
            context.clear(next.bounds)
            (rows[2].sublayers![1] as! LyricsTextLayer).draw(in: context)
            if let sharpPixels {
                require(sharpPixels == Data(bytes: context.data!, count: context.bytesPerRow * context.height),
                        "Sharp and soft lyric layers must share identical glyph pixels before the blur filter")
            }
            costs.append(CACurrentMediaTime() - begin)
            positions.append(rows[2].position.y)
            require(abs(baseBrightness() - 0.48) < 0.001,
                    "Unsung text must retain its resting brightness throughout cue activation and motion")
            if frame == 30 {
                let text = next.string as! NSAttributedString
                let sweep = text.attribute(NSAttributedString.Key("SpatialLyricsSweep"), at: 0,
                    effectiveRange: nil) as? Double ?? 0
                require(sweep == 0 && rows[1].position.y < anchor
                        && rows[2].position.y < upcomingY && rows[2].position.y > anchor,
                        "The next line must scroll into position before singing without advancing its brush")
                require(text.attribute(.shadow, at: 0, effectiveRange: nil) == nil,
                        "The future lyric must wait for its glow timestamp")
            }
            if frame == 3 {
                require(time < 3.4 && rows[1].position.y < anchor
                        && abs(rows[2].position.y - upcomingY) < 0.01,
                        "The previous row must visibly lead while the next row waits to follow")
            }
            if frame == 72 {
                require(abs(rows[2].position.y - anchor) < 0.01 && time < 3.4,
                        "The next lyric must land before voice onset even when the previous voice has not finished")
            }
            if frame == 216 {
                require(abs(rows[2].position.y - anchor) < 0.1 && abs(rows[1].opacity - 0.48) < 0.01
                        && abs((rows[1].position.y - rows[0].position.y) - oldSpacing) < 0.1,
                        "The handoff must settle on schedule and preserve prior-row spacing")
            }
        }
        require(zip(positions, positions.dropFirst()).allSatisfy { $1 <= $0 }
                && abs(positions[3] - upcomingY) < 0.01 && abs(positions.last! - anchor) < 0.01
                && next.lyricLayout!.lines == originalLines,
                "The word-timed handoff must preserve wrapping and the 585 ms reading-row deadline")
        let p95 = costs.sorted()[Int(Double(costs.count - 1) * 0.95)] * 1000
        require(p95 < 1000 / 120, String(format: "Word animation updates and glyph drawing must fit the 120 Hz frame budget; p95 %.3f ms", p95))
        // Return to an earlier cue while the former incoming row is still
        // visible. Its unsung base must stay stable during the whole fade.
        time = 1.8
        configure(1, active: 1)
        let returningAt = CACurrentMediaTime()
        for frame in 0..<60 {
            canvas.displayFrame(at: returningAt + Double(frame) / 60)
            require(abs(baseBrightness() - 0.48) < 0.001,
                    "Returning a previewed lyric to its resting state must not leave a double-dimmed cached row")
        }
        print(String(format: "PASS voice-aligned handoff: overlapping lyrics land at the next voice within 585 ms total; draw p95 %.3f ms", p95))
    }

    @MainActor private static func verifyCompletedCueDeparture() throws {
        for scenario in ["subtitle", "final", "paused", "browsing", "reduced"] {
            let subtitle = scenario == "subtitle" ? " <span begin=\"3\" end=\"4\">(echo)</span>" : ""
            let next = ""
            let document = PlaybackLyricsDocument("""
            <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1"><span begin="1" end="4">Held</span>\(subtitle)</p>\(next)</div></body></tt>
            """)
            let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 340, height: 500),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 340, height: 500))
            window.contentView = canvas
            defer { canvas.suspend(); window.close() }
            var time = 3.8
            var playing = scenario != "paused"
            func configure() {
                canvas.configure(document: document, activeCue: 0, scrollCue: 0, canSeek: false,
                    isPresented: true, reduceMotion: scenario == "reduced", increasedContrast: false,
                    seek: { _ in }, playbackTime: { time }, isPlaying: playing)
                canvas.layoutSubtreeIfNeeded()
            }
            configure()
            let row = canvas.layer!.lyricCueLayers.first!
            let anchor = row.position.y
            let start = CACurrentMediaTime()
            time = 3.99
            canvas.displayFrame(at: start + 0.19)
            require(abs(row.position.y - anchor) < 0.01,
                    "A held word must finish before its row departs during a gap")
            if scenario == "browsing" { canvas.scroll(by: -20) }
            if scenario == "subtitle" {
                time = 4.12
                canvas.displayFrame(at: start + 0.32)
                require(abs(row.position.y - anchor) < 0.01,
                        "Parenthetical lyrics must finish retracting before the main row departs")
            }
            let end = scenario == "subtitle" ? 4.14 : 4.01
            time = end
            canvas.displayFrame(at: start + end - 3.8)
            if scenario == "reduced" {
                require(abs(row.position.y - anchor) < 0.01, "Reduced motion must retain the completed final lyric")
            }
            time = end + 0.7
            canvas.displayFrame(at: start + end - 3.8 + 0.7)
            if scenario == "paused" {
                require(abs(row.position.y - anchor) < 0.01, "Pausing must not advance the lyric anchor")
                playing = true
                configure()
                canvas.displayFrame(at: CACurrentMediaTime() + 0.7)
            } else if scenario == "browsing" {
                require(canvas.browsing && abs(row.position.y - anchor - canvas.manualOffset) < 0.5,
                        "Completion must not pull the list away during manual browsing")
                continue
            }
            require(abs(row.position.y - anchor) < 0.01,
                    "The final lyric must remain at its reading position after completion")
            require(row.opacity > 0.99, "The retained final lyric must remain readable after completion")
            time = 2
            configure()
            let returnAt = CACurrentMediaTime()
            for frame in 0...60 { canvas.displayFrame(at: returnAt + Double(frame) / 60) }
            require(abs(row.position.y - anchor) < 0.01,
                    "Seeking backward must restore a completed lyric to the reading anchor")
        }
        print("PASS final cue retention; pause, browsing, reduced motion and backward seek")
    }

    @MainActor private static func verifyGapHandoff() throws {
        for gap in [0.5001, 0.51, 0.8, 1.199, 1.2, 4.999] {
            let duration = 0.585
            let nextTime = 4 + gap
            let document = PlaybackLyricsDocument("""
            <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1"><span begin="1" end="4">Before</span></p><p begin="\(nextTime)"><span begin="\(nextTime)" end="\(nextTime + 3)">After</span></p></div></body></tt>
            """)
            let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 340, height: 500),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 340, height: 500))
            window.contentView = canvas
            defer { canvas.suspend(); window.close() }
            var time = min(3.5, nextTime - 1.41)
            func configure(_ scroll: Int) {
                canvas.configure(document: document, activeCue: document.activeCueIndex(at: time),
                    scrollCue: scroll, canSeek: false, isPresented: true, reduceMotion: false,
                    increasedContrast: false, seek: { _ in }, playbackTime: { time }, isPlaying: true)
                canvas.layoutSubtreeIfNeeded()
            }
            configure(0)
            let rows = canvas.layer!.lyricCueLayers
            let anchor = rows[0].position.y
            let upcoming = rows[1].position.y
            time = nextTime - 1.4
            configure(1)
            let started = CACurrentMediaTime()
            time = nextTime - 0.536
            canvas.displayFrame(at: started + 0.864)
            require(abs(rows[0].position.y - anchor) < 0.01 && abs(rows[1].position.y - upcoming) < 0.01,
                    "A gap between lyric lines must preserve both lyric positions until the final 535 ms")
            time = nextTime - 0.535
            canvas.displayFrame(at: started + 0.865)
            var positions: [CGFloat] = []
            let followDelay = 0.035
            let frameCount = Int(ceil(duration * 120))
            for frame in 0...frameCount {
                let elapsed = Double(frame) / 120
                time = nextTime - 0.535 + elapsed
                canvas.displayFrame(at: started + 0.865 + elapsed)
                positions.append(rows[1].position.y)
                require(rows[1].position.y - rows[0].position.y >= upcoming - anchor - 0.01,
                        "The outgoing row must remain ahead of the incoming row throughout the scroll")
                if frame == Int(followDelay * 120) {
                    require(rows[0].position.y < anchor - 0.5 && abs(rows[1].position.y - upcoming) < 0.01,
                            "The first row must visibly move upward before the second row follows")
                }
            }
            let travelDuration = duration - followDelay
            let midpointFrame = Int(((followDelay + travelDuration / 2) * 120).rounded())
            require(abs(positions.first! - upcoming) < 0.01 && abs(positions.last! - anchor) < 0.01
                    && zip(positions, positions.dropFirst()).allSatisfy { $1 <= $0 }
                    && Set(positions.filter { $0 > anchor + 0.01 && $0 < upcoming - 0.01 }).count >= Int(travelDuration * 120) - 8
                    && abs(positions[midpointFrame] - (upcoming + (anchor - upcoming) * 0.8125)) < (upcoming - anchor) * 0.025
                    && abs((rows[1].position.y - rows[0].position.y) - (upcoming - anchor)) < 0.01,
                    "Gap handoffs must retain the preparation lead, stagger the next row and restore their final spacing")
        }
        print("PASS all gap lengths: 535 ms preparation lead and a 585 ms sequential scroll")
    }

    @MainActor private static func verifyAdjacentCueDepartureSpeed() throws {
        let document = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1"><span begin="1" end="2.9">Before</span></p><p begin="3"><span begin="3" end="4.8">After</span></p></div></body></tt>
        """)
        let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 340, height: 500),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 340, height: 500))
        window.contentView = canvas
        var time = 1.59
        func configure(_ scroll: Int) {
            canvas.configure(document: document, activeCue: document.activeCueIndex(at: time), scrollCue: scroll, canSeek: false,
                isPresented: true, reduceMotion: false, increasedContrast: false, seek: { _ in },
                playbackTime: { time }, isPlaying: true)
            canvas.layoutSubtreeIfNeeded()
        }
        defer { canvas.suspend(); window.close() }
        configure(0)
        let rows = canvas.layer!.lyricCueLayers
        let anchor = rows[0].position.y
        let incomingY = rows[1].position.y
        time = 1.60
        configure(1)
        let started = CACurrentMediaTime()
        time = 2.464
        canvas.displayFrame(at: started + 0.864)
        require(abs(rows[0].position.y - anchor) < 0.01 && rows[0].opacity > 0.99
                && abs(rows[1].position.y - incomingY) < 0.01,
                "The outgoing lyric must remain in position until 535 ms before the next voice")
        time = 2.465
        canvas.displayFrame(at: started + 0.865)
        var positions: [CGFloat] = []
        for frame in 0...72 {
            let elapsed = Double(frame) / 120
            time = 2.465 + elapsed
            canvas.displayFrame(at: started + 0.865 + elapsed)
            positions.append(rows[1].position.y)
            if frame == 33 {
                let outgoingTravel = (anchor - rows[0].position.y) / (incomingY - anchor)
                require(abs(outgoingTravel - 0.8125) < 0.025,
                        "The outgoing row must complete its travel with a smooth ease-out over 550 ms")
            }
            if frame == 4 {
                require(rows[0].position.y < anchor - 0.5 && abs(rows[1].position.y - incomingY) < 0.01,
                        "Consecutive lyrics must let the first row move up for 35 ms before the second follows")
            }
            require(rows[1].position.y - rows[0].position.y >= incomingY - anchor - 0.01,
                    "The next lyric must smoothly follow the first row without overtaking it")
        }
        require(abs(positions[0] - incomingY) < 0.1 && abs(positions.last! - anchor) < 0.1
                && Set(positions.filter { $0 > anchor + 0.1 && $0 < incomingY - 0.1 }).count >= 28
                && positions[60] > anchor + 0.1 && abs(positions[72] - anchor) < 0.1
                && zip(positions, positions.dropFirst()).allSatisfy { $1 <= $0 },
                "The incoming row must follow 35 ms later and land before the next voice within 585 ms total")
        require(rows[0].opacity < 1 && rows[0].opacity > 0.48,
                "The outgoing row must begin fading after its voice finishes without an abrupt opacity jump")
        // The outgoing voice ends at 2.9 s, after scrolling has begun.
        // Its fade must start at voice completion and retain the full duration.
        for frame in 73...132 {
            let elapsed = Double(frame) / 120
            time = 2.465 + elapsed
            canvas.displayFrame(at: started + 0.865 + elapsed)
        }
        require(abs(rows[0].opacity - 0.48) < 0.01,
                "The outgoing row must settle at resting brightness after its post-vocal fade")
        print("PASS adjoining lyrics: 585 ms total including the 35 ms follow delay; next row lands before voice onset")
    }

    @MainActor private static func verifyStableGlyphDrawing() throws {
        let clock = PlaybackClockState()
        clock.elapsed = 10
        let sampledAt = ProcessInfo.processInfo.systemUptime
        let firstFrame = clock.lyricPresentationTime(isPlaying: true, at: sampledAt + 1 / 120)
        let secondFrame = clock.lyricPresentationTime(isPlaying: true, at: sampledAt + 2 / 120)
        require(abs(secondFrame - firstFrame - 1 / 120) < 0.0001,
                "Lyrics must advance between transport ticks on a 120 Hz display")
        require(clock.lyricPresentationTime(isPlaying: false, at: sampledAt + 1) == 10
                && clock.lyricPresentationTime(isPlaying: true, at: sampledAt + 1) < 10.034,
                "Paused lyrics must freeze, and stalled audio must stop lyric extrapolation")
        clock.elapsed = 2
        require(clock.lyricPresentationTime(isPlaying: true) < 2.01,
                "Seeking backward must reset the interpolated lyric clock immediately")
        print("PASS lyric frame clock advances at 120 Hz, freezes on pause/stall and resets on seek")
        let text = NSMutableAttributedString(string: "MMMM\nWWWW", attributes: [
            .font: NSFont.systemFont(ofSize: 30, weight: .bold), .foregroundColor: NSColor.white
        ])
        let layout = LyricsTextLayout(text: text, width: 260)
        let layer = LyricsTextLayer()
        layer.bounds = CGRect(x: 0, y: 0, width: 260, height: layout.height)
        layer.lyricLayout = layout
        let height = Int(layout.height * 2)
        func renderedPixels(_ value: NSAttributedString) -> [UInt8] {
            let context = CGContext(data: nil, width: 520, height: height,
                bitsPerComponent: 8, bytesPerRow: 520 * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            // Match the top-down context supplied by AppKit to the text layer.
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 2, y: -2)
            layer.string = value
            layer.draw(in: context)
            return Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self),
                count: context.bytesPerRow * context.height))
        }
        func occupiedBands(_ value: NSAttributedString) -> [ClosedRange<Int>] {
            let pixels = renderedPixels(value)
            let occupied = (0..<height).filter { y in
                (0..<520).contains { x in pixels[(y * 520 + x) * 4 + 3] > 64 }
            }
            var bands: [ClosedRange<Int>] = []
            for y in occupied {
                if let last = bands.last, y == last.upperBound + 1 {
                    bands[bands.count - 1] = last.lowerBound...y
                } else { bands.append(y...y) }
            }
            return bands
        }
        let before = occupiedBands(text)
        text.addAttribute(.baselineOffset, value: 2, range: NSRange(location: 0, length: 4))
        let after = occupiedBands(text)
        require(before.count == 2 && after.count == 2, "Both lyric lines must draw independently")
        require(after[0].lowerBound == before[0].lowerBound - 4
                && after[0].upperBound == before[0].upperBound - 4 && after[1] == before[1],
                "A 2 pt word lift must move only that line upward, leaving the lower line's pixels fixed")
        print("PASS rendered word lift moves upward without moving the lower lyric line")
        text.addAttribute(.baselineOffset, value: 0.10, range: NSRange(location: 0, length: 4))
        let subpixelBefore = renderedPixels(text)
        text.addAttribute(.baselineOffset, value: 0.15, range: NSRange(location: 0, length: 4))
        let subpixelAfter = renderedPixels(text)
        require(subpixelBefore != subpixelAfter,
                "Tiny upward steps must render distinct pixels instead of snapping to the device-pixel grid")
        print("PASS subpixel character lift renders continuous movement below one device pixel")
        let restingBands = occupiedBands(text)
        text.addAttribute(NSAttributedString.Key("SpatialLyricsEmphasis"), value: 1.10,
            range: NSRange(location: 0, length: 1))
        let emphasizedBands = occupiedBands(text)
        require(emphasizedBands[0].lowerBound < restingBands[0].lowerBound
                && emphasizedBands[0].upperBound == restingBands[0].upperBound
                && emphasizedBands[1] == restingBands[1],
                "Held-note emphasis must expand individual glyph ink above the retained baseline without moving other lines")
        print("PASS held-note glyph expansion preserves the baseline and surrounding lyric layout")

        let unsung = NSMutableAttributedString(string: "MMMM", attributes: [
            .font: NSFont.systemFont(ofSize: 30, weight: .bold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.48),
            NSAttributedString.Key("SpatialLyricsBright"): NSColor.white,
            NSAttributedString.Key("SpatialLyricsSweep"): 0.0,
            NSAttributedString.Key("SpatialLyricsSweepRange"): NSValue(range: NSRange(location: 0, length: 4))
        ])
        layer.lyricLayout = LyricsTextLayout(text: unsung, width: 260)
        let dimPixels = renderedPixels(unsung)
        let halo = NSShadow()
        halo.shadowColor = NSColor.white.withAlphaComponent(0.36)
        halo.shadowBlurRadius = 3
        unsung.addAttribute(.shadow, value: halo, range: NSRange(location: 0, length: 4))
        let haloPixels = renderedPixels(unsung)
        let core = stride(from: 3, to: dimPixels.count, by: 4).filter { dimPixels[$0] >= 120 }
        require(!core.isEmpty && core.allSatisfy { haloPixels[$0] < 155 },
                "Preparing a halo must preserve the dim fill of unsung glyphs")
        require(stride(from: 3, to: dimPixels.count, by: 4).contains {
            dimPixels[$0] == 0 && haloPixels[$0] > 2
        }, "A glow must draw visible light outside the glyph contour")
        print("PASS rendered glow preserves unsung glyph brightness and adds an outer halo")
        let bloomKey = NSAttributedString.Key("SpatialLyricsBloom")
        let bloom = NSShadow()
        bloom.shadowColor = NSColor.white.withAlphaComponent(0.36)
        bloom.shadowBlurRadius = 21
        unsung.addAttribute(bloomKey, value: bloom, range: NSRange(location: 0, length: 4))
        let bloomPixels = renderedPixels(unsung)
        let expandedHalo = stride(from: 3, to: dimPixels.count, by: 4).filter {
            haloPixels[$0] < 2 && bloomPixels[$0] > 3
        }
        require(expandedHalo.count > 100 && core.allSatisfy { bloomPixels[$0] < 155 },
                "The outer bloom must extend beyond the tight halo while preserving unsung glyph fill")
        print("PASS broad bloom renders independently of the tight text halo")

        let document = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1"><span begin="1" end="1.3">Ea</span><span begin="1.3" end="4">sy</span></p></div></body></tt>
        """)
        let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 300, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 300, height: 400))
        window.contentView = canvas
        defer { canvas.suspend(); window.close() }
        var time = 4.05
        canvas.configure(document: document, activeCue: 0, scrollCue: 0, canSeek: false,
            isPresented: true, reduceMotion: false, increasedContrast: false, seek: { _ in },
            playbackTime: { time }, isPlaying: true)
        canvas.layoutSubtreeIfNeeded()
        canvas.displayFrame(at: CACurrentMediaTime())
        let glowing = (canvas.layer!.lyricCueLayers.first!.sublayers!.first as! CATextLayer).string as! NSAttributedString
        require(glowing.string == "Easy"
                && (0..<glowing.length).allSatisfy { glowing.attribute(.shadow, at: $0, effectiveRange: nil) is NSShadow }
                && ((glowing.attribute(.shadow, at: 0, effectiveRange: nil) as? NSShadow)?.shadowColor?.alphaComponent ?? 1) < 0.4,
                "A held syllable must show a subtle synchronized glow across the whole lexical word")
        print("PASS split TTML syllables share one whole-word glow")
        let glyphLayer = canvas.layer!.lyricCueLayers.first!.sublayers!.first as! LyricsTextLayer
        func sample(_ instant: Double) -> NSAttributedString {
            time = instant
            canvas.displayFrame(at: CACurrentMediaTime())
            return glyphLayer.string as! NSAttributedString
        }
        func bloomAlpha(_ value: NSAttributedString, _ index: Int) -> CGFloat {
            (value.attribute(bloomKey, at: index, effectiveRange: nil) as? NSShadow)?
                .shadowColor?.alphaComponent ?? 0
        }
        let early = sample(1.5)
        let middle = sample(2.8)
        let release = sample(3.9)
        require(bloomAlpha(early, 0) == bloomAlpha(early, 3)
                && bloomAlpha(middle, 2) > bloomAlpha(early, 2)
                && bloomAlpha(release, 0) < bloomAlpha(middle, 0),
                "A held word shares one bloom envelope and releases before its end")
        var previousLifts = [CGFloat](repeating: 0, count: 4)
        var previousScales = [CGFloat](repeating: 1, count: 4)
        let emphasisKey = NSAttributedString.Key("SpatialLyricsEmphasis")
        for frame in 0...480 {
            let text = sample(0.6 + Double(frame) / 120)
            for index in 0..<4 {
                let lift = text.attribute(.baselineOffset, at: index, effectiveRange: nil) as? CGFloat ?? 0
                let scale = text.attribute(emphasisKey, at: index, effectiveRange: nil) as? CGFloat ?? 1
                require(scale >= 1 && scale <= 1.065 && lift >= 0 && lift <= 1.3001,
                        "Held glyphs use subtle perspective and a bounded baseline lift")
                require(lift >= previousLifts[index] - 0.0001
                        && abs(lift - previousLifts[index]) < 0.16
                        && abs(scale - previousScales[index]) < 0.005,
                        "Character lift and perspective release must remain continuous at 120 Hz")
                previousLifts[index] = lift
                previousScales[index] = scale
            }
            require(previousLifts[0] >= previousLifts[3],
                    "The last character must not overtake the first character's rise")
        }
        require(previousLifts.allSatisfy { abs($0 - 1.3) < 0.01 }
                && previousScales.allSatisfy { abs($0 - 1) < 0.0001 },
                "Completed characters keep their raised baseline and release all perspective")
        require(bloomAlpha(sample(4.29), 0) == 0 && glyphLayer.drawingPadding >= 12
                && glyphLayer.frame.minX < 0 && glyphLayer.frame.minY < 0,
                "The bloom must finish its tail and have room outside the measured text bounds")
        print("PASS held-word bloom builds across letters, releases gradually and has unclipped drawing bounds")
    }

    @MainActor private static func verifyLyricPreparation() async throws {
        for wordTimed in [true, false] {
            let source = wordTimed ? """
            <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="0"><span begin="0" end="1">Before</span></p><p begin="6"><span begin="6" end="6.4">Next</span> <span begin="6.4" end="6.8">line</span></p></div></body></tt>
            """ : "[00:00]Before\n[00:01]\n[00:06]Next line"
            let document = PlaybackLyricsDocument(source)
            let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 340, height: 500),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 340, height: 500))
            window.contentView = canvas
            window.orderFront(nil)
            var time = 5.4
            func configure(playing: Bool = true, reduced: Bool = false) {
                canvas.configure(document: document, activeCue: document.activeCueIndex(at: time),
                    scrollCue: document.scrollCueIndex(at: time, preDelay: PlaybackLyricsTiming.scrollPreDelay), canSeek: false,
                    isPresented: true, reduceMotion: reduced, increasedContrast: false, seek: { _ in },
                    playbackTime: { time }, isPlaying: playing)
                canvas.layoutSubtreeIfNeeded()
            }
            configure()
            defer { canvas.suspend(); window.close() }
            let textLayer = canvas.layer!.lyricCueLayers.last!.sublayers!.first as! LyricsTextLayer
            let originalLines = textLayer.lyricLayout!.lines
            func glow() -> CGFloat {
                let value = textLayer.string as! NSAttributedString
                return (value.attribute(.shadow, at: 0, effectiveRange: nil) as? NSShadow)?
                    .shadowColor?.alphaComponent ?? 0
            }
            require(glow() == 0, "The incoming line must have no halo 0.6 seconds early")
            // An incoming row can move into position during silence, but
            // that preparation must not create an advance halo.
            try await Task.sleep(for: .milliseconds(400))
            time = 5.85
            try await Task.sleep(for: .milliseconds(80))
            require(glow() == 0, "Incoming lyrics must remain unlit before their voice or character motion starts")
            time = 6
            configure()
            require(glow() == 0, "The glow envelope must start from zero at the cue")
            time = 6.12
            canvas.displayFrame(at: CACurrentMediaTime())
            require(wordTimed ? glow() == 0 : glow() > 0,
                    "Untimed lines may fade in their halo with the voice; short timed words use only the brush")
            if wordTimed {
                let value = textLayer.string as! NSAttributedString
                require((value.attribute(NSAttributedString.Key("SpatialLyricsSweep"), at: 0,
                    effectiveRange: nil) as? Double ?? 0) > 0,
                    "The brush must advance after voice onset without an advance glow")
            }
            time = 6.53
            configure()
            canvas.displayFrame(at: CACurrentMediaTime())
            require(glow() == 0, "The line onset halo must finish its release")
            time = 6.12
            configure(playing: false, reduced: true)
            let paused = glow()
            canvas.displayFrame(at: CACurrentMediaTime() + 1)
            require(glow() == paused && textLayer.lyricLayout!.lines == originalLines,
                    "Backward seek, pause and reduced motion must preserve clock-based glow and text layout")
        }
        print("PASS no advance glow; voice-aligned halo, brush timing, fade, pause and backward seek")
    }
}
