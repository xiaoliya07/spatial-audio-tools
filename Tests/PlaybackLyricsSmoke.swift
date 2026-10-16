import AVFoundation
import AppKit
import Foundation
import QuartzCore
import SwiftUI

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
        require(PlaybackLyricsDocument("[offset:-500]\n[00:01.00]Delayed").cues.first?.time == 1.5)
        let plain = PlaybackLyricsDocument("[ti:Hidden]\nPlain line\n第二行")
        require(plain.cues.isEmpty && plain.plainLines == ["Plain line", "第二行"])
        let enhanced = PlaybackLyricsDocument("[00:01.00]<00:01.00>Hello <00:01.50>world\n译文")
        require(enhanced.cues.first?.text == "Hello world\n译文")
        let invalid = PlaybackLyricsDocument("[00:99.00]Invalid time\n[00:NaN]Invalid number")
        require(invalid.cues.isEmpty)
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
        try verifyTTMLWordRendering(ttml)
        try verifyTrailingParentheticalEntrance()
        try verifyStableGlyphDrawing()
        try verifyLineLiftAndBrush()
        try verifyLyricsAppearanceAndActivation()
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
        let hoveredRow = canvas.layer!.sublayers![1]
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
        if !canvas.layer!.sublayers!.allSatisfy({ $0.sublayers![1].opacity == 0 }) {
            fatalError("Manual browsing must show sharp lyrics throughout the list")
        }
        try await Task.sleep(for: .seconds(4.2))
        canvas.displayFrame(at: CACurrentMediaTime() + 1)
        if canvas.browsing { fatalError("Automatic following must resume after the browsing timeout") }
        if !canvas.layer!.sublayers!.contains(where: { !$0.isHidden && $0.sublayers![1].opacity > 0.1 }) {
            fatalError("Automatic following must restore the lyrics' blur")
        }
        print("PASS manual browsing removes blur and automatic following restores it")

        // Hidden/revealed lyrics resume at the current cue, with the full document intact.
        configure(30, presented: false)
        configure(30)
        require(!canvas.browsing && canvas.manualOffset == 0)
        let retainedLayers = canvas.layer!.sublayers!
        require(abs(retainedLayers[30].position.y - canvas.bounds.height * 0.045) < 0.1,
                     "Revealing lyrics must position the current cue before the first display tick")
        require(Set(retainedLayers.map { $0.position.y }).count == document.cues.count,
                     "Revealing lyrics must not expose rows piled at their default position")
        print("PASS lyrics are fully positioned before the inspector reveals them")
        canvas.displayFrame(at: CACurrentMediaTime() + 1)
        let beforeY = retainedLayers[31].position.y
        configure(31)
        let start = CACurrentMediaTime()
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
        require(zip(retainedLayers, canvas.layer!.sublayers!).allSatisfy { $0 === $1 }, "Frames must reuse glyph layers")
        let p95 = frameCosts.sorted()[57] * 1000
        print(String(format: "PASS 60 Hz lyric interpolation with retained glyphs; frame update p95 %.3f ms", p95))
        require(Set(outgoingPositions).count > 12, "Outgoing lyrics need visible intermediate motion")
        require(zip(outgoingPositions, outgoingPositions.dropFirst()).allSatisfy { $1 <= $0 },
                     "Outgoing lyrics must move continuously toward their destination")
        require(abs(outgoingPositions[8] - outgoingPositions[0]) < 0.1 && outgoingBrightness[8] < 0.9,
                     "The previous cue must dim before the rows start moving")
        require(incomingBrightness[16] > incomingBrightness[0] && outgoingBrightness[16] > outgoingBrightness.last!
                && incomingBrightness[30] > 0.9,
                     "Incoming brightening and outgoing dimming must overlap without a dark pause")
        require(abs(outgoingPositions[34] - outgoingPositions.last!) < 0.1,
                     "Outgoing lyrics must clear their space ahead of incoming lyrics")
        require(retainedLayers[30].opacity > 0.2,
                     "Previous lyrics must remain visible above the current cue")
        require(Set(incomingBrightness).count > 12 && Set(outgoingBrightness).count > 8,
                     "Both brightening and dimming need visible intermediate frames")
        require(incomingBrightness[6] < 0.65 && outgoingBrightness[6] > 0.4 && outgoingBrightness[6] < 0.9,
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
        require(arrivalFrame(followingProgress[1]) - arrivalFrame(progress) <= 4,
                     "Staggered rows should settle together without leaving the reading line isolated")
        print("PASS lyric transitions have an early lift, soft landing and ordered row stagger")
        let highRefreshBeforeY = retainedLayers[32].position.y
        configure(32)
        let highRefreshStart = CACurrentMediaTime()
        var highRefreshPositions: [CGFloat] = []
        for frame in 0..<120 {
            canvas.displayFrame(at: highRefreshStart + Double(frame) / 120)
            highRefreshPositions.append(retainedLayers[32].position.y)
        }
        require(Set(highRefreshPositions).count > 24, "High refresh displays need additional intermediate frames")
        require(zip(highRefreshPositions, highRefreshPositions.dropFirst()).allSatisfy { $1 <= $0 },
                     "120 Hz interpolation must remain continuous")
        require(abs(retainedLayers[32].position.y - canvas.bounds.height * 0.045) < 0.1,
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
        require(abs(retainedLayers[34].position.y - canvas.bounds.height * 0.045) < 0.1)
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
        require(abs(retainedLayers[40].position.y - canvas.bounds.height * 0.045) < 0.1)
        canvas.configure(document: document, activeCue: 40, scrollCue: 40, canSeek: false,
            isPresented: true, reduceMotion: true, increasedContrast: true, seek: { seeks.append($0) })
        require(!canvas.activateCue(0) && seeks == [21, 21])
        print("PASS hidden-panel recovery, reduced motion and disabled lyric seeking")
    }

    @MainActor private static func verifyLyricsTitlebarLayout() async throws {
        let document = PlaybackLyricsDocument("[00:00.00]Previous lyric\n[00:03.00]Current lyric\n[00:06.00]Next lyric")
        let surface = PlaybackLyricsSurface(document: document, activeCue: 1, scrollCue: 1,
            canSeek: false, isPresented: true, reduceMotion: false, increasedContrast: false, seek: { _ in })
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
        let inset = canvas.safeAreaInsets.top
        let expectedAnchor = inset + (canvas.bounds.height - inset) * 0.045
        if abs(canvas.layer!.sublayers![1].position.y - expectedAnchor) >= 1 {
            fatalError("Extending the drawing area must preserve the current lyric's reading position")
        }
        let mask = canvas.layer!.mask as! CAGradientLayer
        require(mask.locations![1].doubleValue * canvas.bounds.height <= 12.1,
                "The top transition must stay at the window edge instead of covering previous lyrics")
        if canvas.layer!.sublayers![0].isHidden || canvas.layer!.sublayers![0].sublayers![1].opacity == 0 {
            fatalError("The previous lyric must stay visible with a soft upper blur")
        }
        print("PASS nested lyric hosting draws through the titlebar while preserving the reading anchor")
    }

    @MainActor private static func verifyTTMLWordRendering(_ document: PlaybackLyricsDocument) throws {
        let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 340, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 340, height: 500))
        window.contentView = canvas
        var time = 10.2
        canvas.configure(document: document, activeCue: 0, scrollCue: 0,
            canSeek: false, isPresented: true, reduceMotion: false, increasedContrast: false,
            seek: { _ in }, playbackTime: { time }, isPlaying: true)
        canvas.layoutSubtreeIfNeeded()
        canvas.displayFrame(at: CACurrentMediaTime())
        defer { canvas.suspend(); window.close() }

        guard let rendered = (canvas.layer?.sublayers?.first?.sublayers?.first as? CATextLayer)?.string as? NSAttributedString else {
            fatalError("TTML lyrics must render as timed attributed text")
        }
        let subtitleRange = (rendered.string as NSString).range(of: "hold me")
        let hiddenColor = rendered.attribute(.foregroundColor, at: subtitleRange.location, effectiveRange: nil) as? NSColor
        require(rendered.string.contains("\n") && rendered.string.contains("hold me")
                && !rendered.string.hasPrefix("(hold me)") && (hiddenColor?.alphaComponent ?? 1) == 0,
                "Parenthetical TTML text must stay hidden until its main lyric appears")

        time = 10.9
        canvas.displayFrame(at: CACurrentMediaTime() + 0.02)
        guard let rendered = (canvas.layer?.sublayers?.first?.sublayers?.first as? CATextLayer)?.string as? NSAttributedString else {
            fatalError("TTML lyrics must render as timed attributed text")
        }
        let subtitleRangeLater = (rendered.string as NSString).range(of: "hold me")
        let subtitleColor = rendered.attribute(.foregroundColor, at: subtitleRangeLater.location, effectiveRange: nil) as? NSColor
        require((subtitleColor?.alphaComponent ?? 1) > 0 && (subtitleColor?.alphaComponent ?? 1) < 0.5,
                "The subtitle must appear dimly with the main lyric before its own timing")
        let initialLayout = rendered.string
        let textLayer = canvas.layer!.sublayers!.first!.sublayers!.first as! LyricsTextLayer
        let initialLines = textLayer.lyricLayout!.lines
        let initialKissRange = (initialLayout as NSString).range(of: "Kiss")
        let initialKissLine = initialLines.first { NSLocationInRange(initialKissRange.location, $0.range) }
        require(initialKissLine != nil, "English lyrics must be present in the measured layout")

        time = 13
        canvas.displayFrame(at: CACurrentMediaTime() + 0.05)
        guard let rendered = (canvas.layer?.sublayers?.first?.sublayers?.first as? CATextLayer)?.string as? NSAttributedString else {
            fatalError("Active TTML lyrics must render as timed attributed text")
        }
        require(rendered.string.contains("\n") && rendered.string.contains("hold me")
                && !rendered.string.hasPrefix("(hold me)"),
                "Parenthetical TTML text must render as a secondary line")
        require(rendered.string == initialLayout && textLayer.lyricLayout!.lines == initialLines,
                "Word animation must keep the measured line ranges and baselines fixed")
        let longWord = (rendered.string as NSString).range(of: "lasting")
        let firstOffset = rendered.attribute(.baselineOffset, at: longWord.location, effectiveRange: nil) as? CGFloat ?? 0
        let lastOffset = rendered.attribute(.baselineOffset, at: NSMaxRange(longWord) - 1, effectiveRange: nil) as? CGFloat ?? 0
        require(firstOffset > 0 && abs(firstOffset - lastOffset) < 0.001
                && rendered.attribute(.shadow, at: longWord.location, effectiveRange: nil) is NSShadow
                && rendered.attribute(.shadow, at: NSMaxRange(longWord) - 1, effectiveRange: nil) is NSShadow,
                "Long active words must rise and glow uniformly across the whole word")
        let activeSubtitleColor = rendered.attribute(.foregroundColor, at: subtitleRange.location, effectiveRange: nil) as? NSColor
        let activeSubtitleOffset = rendered.attribute(.baselineOffset, at: subtitleRange.location, effectiveRange: nil) as? CGFloat ?? 0
        let subtitleBright = rendered.attribute(NSAttributedString.Key("SpatialLyricsBright"),
            at: subtitleRange.location, effectiveRange: nil) as? NSColor
        let subtitleSweep = rendered.attribute(NSAttributedString.Key("SpatialLyricsSweep"),
            at: subtitleRange.location, effectiveRange: nil) as? Double ?? 0
        require((activeSubtitleColor?.alphaComponent ?? 0) > 0
                && (subtitleBright?.alphaComponent ?? 0) > 0.6
                && subtitleSweep > 0.8 && activeSubtitleOffset > 1.3 && activeSubtitleOffset <= 1.5,
                "Parenthetical lyrics must use the same continuous brush and upward character motion")
        let mainFont = rendered.attribute(.font, at: 0, effectiveRange: nil) as! NSFont
        let subtitleFont = rendered.attribute(.font, at: subtitleRange.location, effectiveRange: nil) as! NSFont
        let traits = NSFontManager.shared
        require(mainFont.familyName == subtitleFont.familyName
                && traits.weight(of: mainFont) == traits.weight(of: subtitleFont),
                "Parenthetical lyrics must share the main lyric's font family and weight")
        let variations = CTFontCopyVariation(mainFont) as? [NSNumber: NSNumber]
        require(variations?[NSNumber(value: 2_003_265_652)]?.doubleValue == 780,
                "The font must use a true intermediate weight rather than round up to Heavy")
        let subtitleLine = initialLines.first { NSLocationInRange(subtitleRange.location, $0.range) }!
        let mainLine = initialLines.last { NSMaxRange($0.range) <= subtitleRange.location }!
        require(subtitleLine.baseline - mainLine.baseline > subtitleFont.ascender + 7,
                "Parenthetical lyrics must have additional space below the main lyric")

        time = 13.2
        canvas.displayFrame(at: CACurrentMediaTime() + 0.06)
        guard let retracting = (canvas.layer?.sublayers?.first?.sublayers?.first as? CATextLayer)?.string as? NSAttributedString else {
            fatalError("Completed subtitles must render their return motion")
        }
        let retractingSubtitleOffset = retracting.attribute(.baselineOffset, at: subtitleRange.location, effectiveRange: nil) as? CGFloat ?? 0
        let retractingSubtitleColor = retracting.attribute(.foregroundColor, at: subtitleRange.location, effectiveRange: nil) as? NSColor
        let retractingMainOffset = retracting.attribute(.baselineOffset, at: longWord.location, effectiveRange: nil) as? CGFloat ?? 0
        require(retractingSubtitleOffset > activeSubtitleOffset && (retractingSubtitleColor?.alphaComponent ?? 1) < 0.6
                && retractingMainOffset > 0.5,
                "The subtitle must retract into its main line before the main lyric returns")
        time = 13.26
        canvas.displayFrame(at: CACurrentMediaTime() + 0.07)
        let quicklyReturned = textLayer.string as! NSAttributedString
        require((quicklyReturned.attribute(.foregroundColor, at: subtitleRange.location,
                    effectiveRange: nil) as! NSColor).alphaComponent == 0,
                "The parenthetical return must finish within 0.14 seconds")

        time = 14.1
        canvas.displayFrame(at: CACurrentMediaTime() + 0.08)
        guard let returningMain = (canvas.layer?.sublayers?.first?.sublayers?.first as? CATextLayer)?.string as? NSAttributedString else {
            fatalError("The main lyric must render its return motion")
        }
        let returningMainOffset = returningMain.attribute(.baselineOffset, at: longWord.location, effectiveRange: nil) as? CGFloat ?? 0
        require(returningMainOffset < retractingMainOffset,
                "The main lyric must return after the subtitle retracts")

        time = 14.5
        canvas.displayFrame(at: CACurrentMediaTime() + 0.1)
        guard let completed = (canvas.layer?.sublayers?.first?.sublayers?.first as? CATextLayer)?.string as? NSAttributedString else {
            fatalError("Completed TTML words must remain rendered")
        }
        let completedWord = (completed.string as NSString).range(of: "lasting")
        require(abs((completed.attribute(.baselineOffset, at: completedWord.location, effectiveRange: nil) as? CGFloat ?? 0)) < 0.01
                && completed.attribute(.shadow, at: completedWord.location, effectiveRange: nil) == nil,
                "After the subtitle finishes, the main lyric must return to baseline")
        let completedSubtitleColor = completed.attribute(.foregroundColor, at: subtitleRange.location, effectiveRange: nil) as? NSColor
        require((completedSubtitleColor?.alphaComponent ?? 1) == 0,
                "The completed subtitle must retract into the main lyric")
    }

    @MainActor private static func verifyTrailingParentheticalEntrance() throws {
        let document = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1"><span begin="1" end="2">Main lyric</span> <span begin="2" end="3.5">(echo)</span></p><p begin="5"><span begin="5" end="5.5">（before）</span> <span begin="5.5" end="6">Main</span></p><p begin="7"><span begin="7" end="8">Main</span> <span begin="8" end="9">（after）</span></p></div></body></tt>
        """)
        require(document.cues[0].subtitleFollowsMain && !document.cues[1].subtitleFollowsMain
                && document.cues[2].subtitleFollowsMain,
                "Both parenthesis styles must retain whether they followed the main lyric")
        let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 300, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 300, height: 400))
        window.contentView = canvas
        var time = 0.9
        canvas.configure(document: document, activeCue: 0, scrollCue: 0, canSeek: false,
            isPresented: true, reduceMotion: false, increasedContrast: false, seek: { _ in },
            playbackTime: { time }, isPlaying: true)
        canvas.layoutSubtreeIfNeeded()
        defer { canvas.suspend(); window.close() }
        let layer = canvas.layer!.sublayers!.first!.sublayers!.first as! LyricsTextLayer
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
        require(sample(0.9).alpha == 0, "Trailing parenthetical lyrics must stay hidden before their main cue")
        let beginning = sample(1)
        let early = sample(1.06)
        let middle = sample(1.12)
        let settled = sample(1.3)
        require(beginning.alpha == 0 && beginning.rise > 10
                && early.alpha > 0 && early.alpha < middle.alpha && middle.alpha < settled.alpha
                && beginning.rise > early.rise && early.rise > middle.rise
                && middle.rise > settled.rise && abs(settled.rise) < 0.001,
                "Trailing parentheses must slide downward from the main baseline while fading into their secondary line")
        let mainLine = lines.first!
        let echoLine = lines.first { NSLocationInRange(echo.location, $0.range) }!
        require(abs(beginning.rise - (echoLine.baseline - mainLine.baseline)) < 0.001,
                "The sliding text must originate at the actual main lyric baseline")
        require(sample(2.3).rise > 0, "After entering, the parenthetical must still float at its own line timing")
        require(sample(3.65).alpha == 0, "The fast return animation must still hide the completed parenthetical")
        time = 1.06
        canvas.configure(document: document, activeCue: 0, scrollCue: 0, canSeek: false,
            isPresented: true, reduceMotion: true, increasedContrast: false, seek: { _ in },
            playbackTime: { time }, isPlaying: true)
        let reduced = sample(time)
        require(abs(reduced.alpha - settled.alpha) < 0.001 && reduced.rise == 0,
                "Reduced motion must show the parenthetical in place without a slide")
        print("PASS trailing parentheses slide down from the main lyric and fade in without reflow")
    }

    @MainActor private static func verifyLineLiftAndBrush() throws {
        let document = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1"><span begin="1" end="1.3">Damn,</span> <span begin="1.3" end="1.5">I</span> <span begin="1.5" end="2">really</span> <span begin="2.2" end="2.5">make</span> <span begin="2.5" end="2.65">it</span> <span begin="2.65" end="2.95">look</span> <span begin="3" end="3.4">ea</span><span begin="3.4" end="6">sy</span></p></div></body></tt>
        """)
        let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 260, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 260, height: 400))
        window.contentView = canvas
        var time = 1.0
        canvas.configure(document: document, activeCue: 0, scrollCue: 0, canSeek: false,
            isPresented: true, reduceMotion: false, increasedContrast: false, seek: { _ in },
            playbackTime: { time }, isPlaying: true)
        canvas.layoutSubtreeIfNeeded()
        let textLayer = canvas.layer!.sublayers!.first!.sublayers!.first as! LyricsTextLayer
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
        require(lift(halfway, at: damn.location) > 0.9 && lift(halfway, at: damn.location) < 1.35
                && lift(halfway, at: damn.location) > lift(halfway, at: really.location)
                && lift(halfway, at: really.location) > lift(halfway, at: NSMaxRange(really) - 1)
                && lift(halfway, at: make.location) == 0 && lift(halfway, at: easy.location) == 0,
                "The visual-line clock must dominate the wave while each character's timing adds a smaller lift")
        let beforeReally = sample(1.49)
        require(lift(beforeReally, at: really.location) > 0
                && lift(beforeReally, at: really.location) < lift(beforeReally, at: damn.location),
                "The line wave must gently carry later characters before their own timing adds its lift")
        let later = sample(1.96)
        require(lift(later, at: damn.location) > lift(halfway, at: damn.location)
                && lift(later, at: NSMaxRange(really) - 1) > lift(halfway, at: NSMaxRange(really) - 1),
                "Completed characters must keep their gentle line-wide finish while late characters follow their own timing")
        let finished = sample(2)
        require(abs(lift(finished, at: NSMaxRange(really) - 1) - 1.5) < 0.01,
                "The last character must finish its 1.5 pt lift at the end of the visual line")
        let liftingWord = sample(3.12)
        require(lift(liftingWord, at: easy.location) > lift(liftingWord, at: NSMaxRange(easy) - 1)
                && liftingWord.attribute(.shadow, at: easy.location, effectiveRange: nil) == nil,
                "A sustained word must lift its characters in order before the whole-word glow starts")
        let glowing = sample(3.4)
        require((easy.location..<NSMaxRange(easy)).allSatisfy {
            glowing.attribute(.shadow, at: $0, effectiveRange: nil) is NSShadow && abs(lift(glowing, at: $0) - 1.5) < 0.01
        }, "Every character of the sustained word must finish lifting before the word glows")
        let glow = glowing.attribute(.shadow, at: easy.location, effectiveRange: nil) as! NSShadow
        require(glow.shadowBlurRadius <= 2.5 && (glow.shadowColor?.alphaComponent ?? 1) <= 0.5,
                "Whole-word glow must appear promptly with a compact, softer halo")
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

        // An interior held word must pause the ordinary line clock entirely.
        let interiorGlow = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1"><span begin="1" end="2">aa</span> <span begin="2" end="5">held</span> <span begin="5" end="6">zz</span> <span begin="6" end="6.5">(one</span> <span begin="6.5" end="7.5">two)</span></p></div></body></tt>
        """)
        canvas.configure(document: interiorGlow, activeCue: 0, scrollCue: 0, canSeek: false,
            isPresented: true, reduceMotion: false, increasedContrast: false, seek: { _ in },
            playbackTime: { time }, isPlaying: true)
        canvas.layoutSubtreeIfNeeded()
        let heldLayer = canvas.layer!.sublayers!.first!.sublayers!.first as! LyricsTextLayer
        func heldSample(_ next: Double) -> NSAttributedString {
            time = next
            canvas.displayFrame(at: CACurrentMediaTime())
            return heldLayer.string as! NSAttributedString
        }
        let glowBeginning = heldSample(2)
        let glowEnding = heldSample(4.8)
        let zz = (glowBeginning.string as NSString).range(of: "zz")
        require(abs(lift(glowBeginning, at: 0) - lift(glowEnding, at: 0)) < 0.001
                && abs(lift(glowBeginning, at: zz.location) - lift(glowEnding, at: zz.location)) < 0.001,
                "An interior glowing word's full duration must be removed from the normal line clock")
        let beforeHeld = heldSample(1.8)
        require(lift(beforeHeld, at: 0) > 0.15,
                "A long held word must not stretch the ordinary characters' lift duration")
        let sub = heldSample(6.75)
        let one = (sub.string as NSString).range(of: "one")
        let two = (sub.string as NSString).range(of: "two")
        require(lift(sub, at: one.location) > lift(sub, at: two.location)
                && lift(sub, at: two.location) > 0
                && lift(sub, at: NSMaxRange(two) - 1) > 0
                && lift(sub, at: NSMaxRange(two) - 1) < lift(sub, at: two.location)
                && (sub.attribute(NSAttributedString.Key("SpatialLyricsSweep"), at: two.location,
                                  effectiveRange: nil) as? Double ?? 0) > 0,
                "Parenthetical characters must follow the visual-line wave with a smaller own-timing contribution")
        print("PASS line-first character wave, smaller own-timing lift, excluded glow time and parenthetical karaoke")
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
        let next = canvas.layer!.sublayers![1].sublayers!.first as! LyricsTextLayer
        let waiting = next.string as! NSAttributedString
        let waitingColor = waiting.attribute(.foregroundColor, at: 0, effectiveRange: nil) as! NSColor
        require(waitingColor.redComponent < 0.3, "Light mode must use gray-black text, including pre-rolled lyrics")
        time = 3
        configure(1)
        let beginning = next.string as! NSAttributedString
        let beginningColor = beginning.attribute(.foregroundColor, at: 0, effectiveRange: nil) as! NSColor
        require(waitingColor == beginningColor,
                "Activating a pre-rolled cue must not replace bright text with a dim base")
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

        // One short TTML span crosses multiple visual lines. Each line must
        // use only its own first/last character's portion of that span's clock.
        let wrapped = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1"><span begin="1" end="2.8">가나다라마바사아자차카타파하가나다라마바사아자차카타파하</span></p></div></body></tt>
        """)
        time = 1
        canvas.configure(document: wrapped, activeCue: 0, scrollCue: 0, canSeek: false,
            isPresented: true, reduceMotion: false, increasedContrast: false, seek: { _ in },
            playbackTime: { time }, isPlaying: true)
        canvas.layoutSubtreeIfNeeded()
        let layer = canvas.layer!.sublayers!.first!.sublayers!.first as! LyricsTextLayer
        let lines = layer.lyricLayout!.lines
        require(lines.count > 1, "The character-timing fixture must span several visual lines")
        let count = wrapped.cues[0].text.count
        time = 1 + 1.8 * Double(NSMaxRange(lines[0].range)) / Double(count)
        canvas.displayFrame(at: CACurrentMediaTime())
        let text = layer.string as! NSAttributedString
        let firstRise = text.attribute(.baselineOffset, at: 0, effectiveRange: nil) as? CGFloat ?? 0
        let nextRise = text.attribute(.baselineOffset, at: lines[1].range.location, effectiveRange: nil) as? CGFloat ?? 0
        require(abs(firstRise - 1.5) < 0.01 && abs(nextRise) < 0.01,
                "A wrapped span must finish the first line's lift before starting the second line's lift")
        require((0..<text.length).allSatisfy { text.attribute(.shadow, at: $0, effectiveRange: nil) == nil },
                "A normal span shorter than the sustained-note threshold must never glow")
        print("PASS light/dark lyric colors, stable cue activation, sustained-note-only glow and per-line character clocks")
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

        let document = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1"><span begin="1" end="1.3">Ea</span><span begin="1.3" end="4">sy</span></p></div></body></tt>
        """)
        let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 300, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 300, height: 400))
        window.contentView = canvas
        defer { canvas.suspend(); window.close() }
        canvas.configure(document: document, activeCue: 0, scrollCue: 0, canSeek: false,
            isPresented: true, reduceMotion: false, increasedContrast: false, seek: { _ in },
            playbackTime: { 2 }, isPlaying: true)
        canvas.layoutSubtreeIfNeeded()
        canvas.displayFrame(at: CACurrentMediaTime())
        let glowing = (canvas.layer!.sublayers!.first!.sublayers!.first as! CATextLayer).string as! NSAttributedString
        require(glowing.string == "Easy"
                && (0..<glowing.length).allSatisfy { glowing.attribute(.shadow, at: $0, effectiveRange: nil) is NSShadow },
                "A held syllable must apply glow to the whole lexical word, including earlier syllables")
        print("PASS split TTML syllables share one whole-word glow")
    }
}
