import AppKit
import QuartzCore

@main struct PlaybackLyricsPerformanceSmoke {
    @MainActor static func main() async {
        setbuf(stdout, nil)
        _ = NSApplication.shared
        verifyFinalRetention()
        verifyIntroSequence()
        verifyGlyphInk()
        verifyViewportRefresh()
        verifySubtitleMotion(subtitleEnd: 3.2)
        verifySubtitleMotion(subtitleEnd: 5)
        verifySubtitleHandoffScroll()
        verifyDelayedScroll()
        await verifyPreparedContents()
        for count in [30, 600] {
            let lines = (0..<count).map { index in
                let start = Double(index) * 4
                return "<p begin=\"\(start)\"><span begin=\"\(start)\" end=\"\(start + 3)\">明日を待っている Easy</span><span begin=\"\(start)\" end=\"\(start + 3)\">(Keep singing)</span></p>"
            }.joined()
            let document = PlaybackLyricsDocument("<tt xmlns=\"http://www.w3.org/ns/ttml\"><body><div>\(lines)</div></body></tt>")
            let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 340, height: 600))
            let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = canvas
            var time = 1.0
            canvas.configure(document: document, activeCue: 0, scrollCue: 0, canSeek: true, isPresented: true,
                reduceMotion: false, increasedContrast: false, seek: { _ in }, playbackTime: { time }, isPlaying: true)
            canvas.layoutSubtreeIfNeeded()
            let textLayers = canvas.layer!.sublayers!.flatMap { $0.sublayers ?? [] }.compactMap { $0 as? LyricsTextLayer }
            let text = textLayers[0]
            let context = CGContext(data: nil, width: Int(text.bounds.width * 2), height: Int(text.bounds.height * 2),
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.translateBy(x: 0, y: text.bounds.height * 2)
            context.scaleBy(x: 2, y: -2)
            let start = CACurrentMediaTime()
            var costs: [Double] = []
            for frame in 0..<180 {
                time = 0.8 + Double(frame) / 120
                let begin = CACurrentMediaTime()
                canvas.displayFrame(at: start + Double(frame) / 120)
                context.clear(text.bounds)
                text.draw(in: context)
                let sharpPixels = frame == 90
                    ? Data(bytes: context.data!, count: context.bytesPerRow * context.height) : nil
                context.clear(text.bounds)
                textLayers[1].draw(in: context)
                if let sharpPixels {
                    precondition(sharpPixels == Data(bytes: context.data!, count: context.bytesPerRow * context.height),
                                 "Sharp and soft text must share identical ink before filtering")
                }
                costs.append((CACurrentMediaTime() - begin) * 1000)
            }
            print(String(format: "PERF %d rows: p50 %.3f ms p95 %.3f ms max %.3f ms", count, costs.sorted()[90], costs.sorted()[170], costs.max()!))
            let p95 = costs.sorted()[Int(Double(costs.count - 1) * 0.95)]
            precondition(p95 < 1000 / 120, "Held-note glyph drawing must fit the 120 Hz CPU frame budget")
            canvas.suspend()
            window.close()
        }
    }

    @MainActor private static func verifyFinalRetention() {
        for source in ["<tt><body><div><p begin=\"1\"><span begin=\"1\" end=\"4\">Last lyric</span><span begin=\"2\" end=\"4\">(echo)</span></p></div></body></tt>",
                       "[00:01]Last lyric\n[00:04]", "[00:01]Last lyric"] {
            var document = PlaybackLyricsDocument(source)
            document.productionCredits = ["创作者：Sample Producer，Sample Composer"]
            let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 340, height: 600))
            let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = canvas
            var time = 3.8
            canvas.configure(document: document, activeCue: 0, scrollCue: 0, canSeek: false, isPresented: true,
                reduceMotion: false, increasedContrast: false, seek: { _ in }, playbackTime: { time }, isPlaying: true)
            canvas.layoutSubtreeIfNeeded()
            let row = canvas.layer!.sublayers!.first { $0.sublayers?.first is LyricsTextLayer }!
            let y = row.position.y
            let credits = canvas.layer!.sublayers!.first { $0.name == "lyricsProductionCredits" } as! CATextLayer
            let footerY = credits.position.y
            let start = CACurrentMediaTime()
            for frame in 0...180 {
                time = 3.8 + Double(frame) / 120
                canvas.displayFrame(at: start + Double(frame) / 120)
                precondition(abs(row.position.y - y) < 0.001 && credits.position.y == footerY,
                             "The last lyric and its credits must stay put after vocal completion or a trailing blank")
            }
            precondition(!credits.isHidden && credits.position.y > y + row.bounds.height
                         && (credits.string as! NSAttributedString).string.contains("Sample Producer"),
                         "Real production credits must be placed below the last lyric")
            canvas.configure(document: document, activeCue: document.cues.count - 1,
                scrollCue: document.cues.count - 1, canSeek: false, isPresented: true,
                reduceMotion: true, increasedContrast: false, seek: { _ in }, playbackTime: { time }, isPlaying: false)
            canvas.displayFrame(at: start + 2)
            precondition(row.position.y == y, "Pausing at a trailing blank must retain the last vocal row")
            time = 2
            canvas.displayFrame(at: start + 3)
            precondition(row.position.y == y, "Rewinding must preserve the last row's reading anchor")
            let creditsText = credits.string as! NSAttributedString
            let creatorRange = (creditsText.string as NSString).range(of: "创作者")
            let creatorFont = creditsText.attribute(.font, at: creatorRange.location, effectiveRange: nil) as! NSFont
            precondition(creatorFont.pointSize == 15 && NSFontManager.shared.traits(of: creatorFont).contains(.boldFontMask),
                         "Creators must use bold footer typography")
            canvas.suspend()
            window.close()
        }
        print("PASS final lyric retained for TTML, LRC and trailing blanks, with production credits below")
    }

    @MainActor private static func verifyIntroSequence() {
        let indicator = PlaybackLyricsIntroIndicator()
        indicator.configure(fontSize: 30, color: .white)
        let dots = indicator.sublayers!
        for handoff in [16.5, 8.4, 5.3, 0.3] {
            let phaseDuration = min(0.24, handoff * 0.22)
            let peak = handoff - phaseDuration
            let swell = peak - min(1.05, handoff * 0.28)
            func update(_ time: Double, reduced: Bool = false, contrast: Bool = false) {
                indicator.update(time: time, start: 0, end: handoff + 0.7, handoff: handoff,
                    reduceMotion: reduced, increasedContrast: contrast)
            }
            update(0)
            precondition(dots[0].opacity == 1 && dots[1].opacity == 0.18 && dots[2].opacity == 0.18,
                         "The first dot must start lit while the other two wait")
            let initialSize = dots[0].affineTransform().a
            let initialY = dots[0].position.y
            precondition(indicator.opacity == 0)
            update(min(0.4, handoff * 0.18) / 2)
            precondition(abs(indicator.opacity - 0.5) < 0.001 && dots[0].position.y < initialY)
            update(0, reduced: true)
            let staticY = dots[0].position.y
            update(peak, reduced: true)
            precondition(dots[0].position.y == staticY)
            update(swell * 0.6)
            precondition(dots[1].opacity > 0.18 && dots[1].opacity < 0.99 && dots[2].opacity == 0.18,
                         "The second light must brighten gradually while the third waits")
            update(swell * 0.84)
            precondition(dots[1].opacity == 1 && dots[2].opacity > 0.18 && dots[2].opacity < 0.99,
                         "The second light must stay lit as the third gradually brightens")
            var previous = dots.map { _ in Float(0) }
            for frame in 0...120 {
                update(swell * Double(frame) / 120)
                let lights = dots.map { $0.opacity }
                precondition(zip(previous, lights).allSatisfy { $0 <= $1 },
                             "Breathing must never dim an already lit dot")
                previous = lights
            }
            update(swell)
            precondition(dots.allSatisfy { $0.opacity == 1 } && abs(dots[0].affineTransform().a - 1) < 0.001,
                         "All dots must be fully lit at the small size before the final swell")
            if handoff == 16.5 {
                update(3)
                let valley = dots[0].affineTransform().a
                update(7.6)
                precondition(dots[0].affineTransform().a > valley + 0.3,
                             "A long intro must breathe back up after its first contraction")
                update(10.2)
                precondition(dots[0].affineTransform().a < valley + 0.01,
                             "Each breathing cycle must return softly to the small size")
            }
            update(peak)
            precondition(dots.allSatisfy { $0.opacity == 1 && abs($0.affineTransform().a - initialSize) < 0.001 },
                         "The fully lit group must reach its maximum size before dismissal")
            let peakWidth = dots[2].position.x - dots[0].position.x
            update(peak + phaseDuration * 0.5)
            precondition(dots[0].affineTransform().a >= 1 && dots[0].affineTransform().a < initialSize
                         && dots[2].position.x - dots[0].position.x >= peakWidth / initialSize
                         && indicator.opacity > 0 && indicator.opacity < 1,
                         "Dismissal must fade while shrinking only to the resting circle size")
            let paused = dots.map { $0.affineTransform().a }
            update(peak + phaseDuration * 0.5)
            precondition(dots.map { $0.affineTransform().a } == paused, "Pause must freeze the intro on playback time")
            update(handoff)
            precondition(indicator.opacity == 0 && dots.allSatisfy { $0.affineTransform().a == 1 },
                         "The intro must fade completely without shrinking into tiny points")
            update(0)
            precondition(dots[0].opacity == 1 && dots[1].opacity == 0.18
                         && dots[0].affineTransform().a == initialSize, "Rewind must restore the initial countdown")
            update(swell, reduced: true, contrast: true)
            precondition(dots.allSatisfy { $0.affineTransform().isIdentity && $0.opacity == 1 },
                         "Reduced motion must keep static sizes while still completing the countdown")
        }
        for explicitBlank in [false, true] {
            let document = PlaybackLyricsDocument(explicitBlank
                ? "[00:00]\n[00:06]First lyric\n[00:09]Next lyric"
                : "[00:06]First lyric\n[00:09]Next lyric")
            let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 340, height: 600))
            let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = canvas
            var time = 0.0
            canvas.configure(document: document, activeCue: 0, scrollCue: 0, canSeek: false, isPresented: true,
                reduceMotion: false, increasedContrast: false, seek: { _ in }, playbackTime: { time }, isPlaying: true)
            canvas.layoutSubtreeIfNeeded()
            let indicator = canvas.layer!.sublayers!.first { $0.name == "lyricsIntro" }!
            let rows = canvas.layer!.sublayers!.filter { $0.sublayers?.first is LyricsTextLayer }
            let first = rows[explicitBlank ? 1 : 0]
            let waitingY = first.position.y
            precondition(!indicator.isHidden, "Both implicit and explicit intros must show the countdown")
            let began = CACurrentMediaTime()
            time = 5.26
            canvas.displayFrame(at: began + 5.26)
            precondition(indicator.sublayers!.allSatisfy { $0.opacity == 1 }
                         && first.position.y == waitingY, "The fully lit peak must precede lyric movement")
            time = 5.5
            canvas.displayFrame(at: began + 5.5)
            precondition(indicator.isHidden && first.position.y == waitingY,
                         "The dots must be hidden when the first lyric handoff begins")
            time = 5.52
            canvas.displayFrame(at: began + 5.52)
            precondition(first.position.y < waitingY,
                         "The first lyric must move immediately after the dots fade, with no intro row delay")
            time = 5.6
            canvas.displayFrame(at: began + 5.6)
            precondition(first.position.y < waitingY, "The first lyric must follow the shrinking dots")
            time = PlaybackLyricsTiming.presentationTime(at: 6 - 0.05)
            canvas.displayFrame(at: began + time)
            let settled = first.position.y
            time = 6.1
            canvas.displayFrame(at: began + 6.1)
            precondition(first.position.y == settled && indicator.isHidden,
                         "The first lyric must settle by voice onset with no duplicate intro")
            time = 0
            canvas.displayFrame(at: began + 7)
            precondition(!indicator.isHidden && indicator.sublayers![0].opacity == 1
                         && indicator.sublayers![1].opacity == 0.18,
                         "Seeking back must restore the countdown in the actual lyric canvas")
            canvas.suspend()
            window.close()
        }
        print("PASS reference intro breathing, gradual retained lights, fully lit final swell, quick exit, long/short intros, pause, rewind and lyric handoff")
    }

    @MainActor private static func verifySubtitleMotion(subtitleEnd: Double) {
        let document = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
        <p begin="2"><span begin="2" end="5">Easy</span><span begin="2.3" end="\(subtitleEnd)">(Keep singing)</span></p>
        <p begin="5.2"><span begin="5.2" end="8">Follow me</span></p>
        </div></body></tt>
        """)
        let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 340, height: 600))
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        defer { canvas.suspend(); window.close() }
        var time = 1.455
        canvas.configure(document: document, activeCue: 0, scrollCue: 0, canSeek: false, isPresented: true,
            reduceMotion: false, increasedContrast: false, seek: { _ in }, playbackTime: { time }, isPlaying: false)
        canvas.layoutSubtreeIfNeeded()
        let rows = canvas.layer!.sublayers!.filter { $0.sublayers?.first is LyricsTextLayer }
        let text = rows[0].sublayers![0] as! LyricsTextLayer
        let began = CACurrentMediaTime()
        func sample(_ moment: Double) -> (alpha: CGFloat, offset: CGFloat) {
            time = moment
            canvas.displayFrame(at: began + moment - 1.455)
            let value = text.string as! NSAttributedString
            let range = (value.string as NSString).range(of: "Keep")
            precondition(range.location != NSNotFound, "Subtitle must remain present throughout its fade")
            let color = value.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as! NSColor
            let offset = (value.attribute(.baselineOffset, at: range.location, effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0
            return (color.alphaComponent, offset)
        }
        let entrance = (0...41).map { sample((2 - 0.535) + Double($0) / 120) }
        precondition(entrance.first!.alpha < 0.001 && entrance.last!.alpha > 0.379,
                     "Parenthetical entrance must fade from transparent to resting ink")
        precondition(entrance[20].alpha > 0.12 && entrance[20].alpha < 0.26,
                     "Entrance must remain gradual at its midpoint")
        for (previous, next) in zip(entrance, entrance.dropFirst()) {
            precondition(next.alpha >= previous.alpha && next.alpha - previous.alpha < 0.02,
                         "Subtitle entrance must progress continuously at 120 Hz")
            precondition(abs(next.offset - previous.offset) < 0.7, "Entrance lift must remain gentle")
        }
        let settled = sample(4.49)
        precondition(settled.alpha > 0.379, "Subtitle must remain visible until the lyric handoff, even after its vocal ends")
        let subtitleRange = ((text.string as! NSAttributedString).string as NSString).range(of: "Keep")
        let paragraph = (text.string as! NSAttributedString).attribute(.paragraphStyle,
            at: subtitleRange.location, effectiveRange: nil) as! NSParagraphStyle
        precondition(paragraph.paragraphSpacingBefore == 4, "Main and parenthetical lyrics must use the compact paragraph gap")
        let returnStart = max(5.2 - 0.535, subtitleEnd)
        let returning = (0..<71).map { sample(returnStart + Double($0) / 120) }
        precondition(returning.first!.alpha > 0.379 && returning.last!.alpha < 0.001,
                     "A parenthetical fades after both the handoff and its own vocal end")
        for (previous, next) in zip(returning, returning.dropFirst()) {
            precondition(next.alpha <= previous.alpha && previous.alpha - next.alpha < 0.025,
                         "Subtitle return must fade without a hard cut")
            precondition(abs(next.offset - previous.offset) < 1.0, "Return travel must remain gentle")
        }
        let positions = rows.map(\.position.y)
        time = returnStart + 0.595
        canvas.displayFrame(at: began + time - 1.455)
        precondition(zip(positions, rows).allSatisfy { abs($0 - $1.position.y) < 4 },
                     "Removing a faded subtitle paragraph must not snap the column")
        // Reverse seek restores the full subtitle, independently of a completed exit.
        let rewound = sample(3)
        precondition(rewound.alpha > 0.379, "Rewind must restore parenthetical visibility")
        print("PASS compact subtitle gap, gradual entrance, handoff-synchronized return (vocal end \(subtitleEnd)), collapse continuity and rewind")
    }

    @MainActor private static func verifySubtitleHandoffScroll() {
        do {
            let next = "<p begin=\"5.2\"><span begin=\"5.2\" end=\"8\">Follow me</span></p>"
            let document = PlaybackLyricsDocument("""
            <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
            <p begin="2"><span begin="2" end="4.5">Easy</span><span begin="2.3" end="3.2">(Keep singing)</span></p>
            \(next)</div></body></tt>
            """)
            let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 340, height: 600))
            let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = canvas
            let handoff = 5.2 - 0.535
            var time = handoff - 0.01
            canvas.configure(document: document, activeCue: 0, scrollCue: 0, canSeek: false, isPresented: true,
                reduceMotion: false, increasedContrast: false, seek: { _ in }, playbackTime: { time }, isPlaying: true)
            canvas.layoutSubtreeIfNeeded()
            let rows = canvas.layer!.sublayers!.filter { $0.sublayers?.first is LyricsTextLayer }
            let initial = rows.map(\.position.y)
            let began = CACurrentMediaTime()
            time = handoff
            canvas.displayFrame(at: began)
            precondition(zip(initial, rows).allSatisfy { abs($0 - $1.position.y) < 0.01 },
                         "Subtitle collapse and lyric handoff must share a continuous starting frame")
            time = handoff + 0.17
            canvas.displayFrame(at: began + 0.17)
            precondition(rows[0].position.y < initial[0] - 5, "Lyric switching must run during subtitle retraction")
            time = handoff + 0.585
            canvas.displayFrame(at: began + 0.585)
            let settled = rows.map(\.position.y)
            time = handoff + 0.70
            canvas.displayFrame(at: began + 0.70)
            precondition(zip(settled, rows).allSatisfy { abs($0 - $1.position.y) < 0.01 },
                         "Completing subtitle retraction must not start a second layout animation")
            canvas.suspend()
            window.close()
        }
        print("PASS subtitle collapse shares the next lyric handoff without a second roll")
    }

    @MainActor private static func verifyDelayedScroll() {
        let lines = (0..<8).map { "[00:\(String(format: "%02d", $0 * 4))]Lyric \($0)" }.joined(separator: "\n")
        let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 340, height: 900))
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        defer { canvas.suspend(); window.close() }
        let handoff = 4 - 0.535
        var time = handoff - 0.01
        canvas.configure(document: PlaybackLyricsDocument(lines), activeCue: 0, scrollCue: 0,
            canSeek: false, isPresented: true, reduceMotion: false, increasedContrast: false,
            seek: { _ in }, playbackTime: { time }, isPlaying: true)
        canvas.layoutSubtreeIfNeeded()
        let rows = canvas.layer!.sublayers!.filter { $0.sublayers?.first is LyricsTextLayer }
        let original = rows.map(\.position.y)
        let distance = original[1] - original[0]
        let began = CACurrentMediaTime()
        time = handoff
        canvas.displayFrame(at: began)
        var starts = [Double?](repeating: nil, count: rows.count)
        var previousTravel: CGFloat = 0
        var previousStep = CGFloat.infinity
        for frame in 1...144 {
            let elapsed = Double(frame) / 120
            time = handoff + elapsed
            canvas.displayFrame(at: began + elapsed)
            for index in rows.indices where starts[index] == nil {
                if original[index] - rows[index].position.y > 0.01 { starts[index] = elapsed }
            }
            let readingTravel = (original[0] - rows[0].position.y) / distance
            let step = readingTravel - previousTravel
            precondition(step >= -0.000001 && (frame <= 9 || step <= previousStep + 0.000001),
                         "Lyric travel must decelerate after its initial acceleration")
            if frame == 1 { precondition(step < 0.01, "Start the roll gently") }
            previousTravel = readingTravel
            previousStep = step
            if frame == 17 {
                precondition(readingTravel > 0.49 && readingTravel < 0.53,
                             "The first quarter must travel about half the distance without the previous initial rush")
            }
            if frame == 54 {
                precondition(readingTravel > 0.97 && readingTravel < 0.99,
                             "A visible slowing tail must continue into the final 100 ms")
            }
            if frame == 69 {
                precondition(rows[1].position.y > original[0] + 0.001,
                             "The incoming row must still be approaching just before its 50 ms reserve")
            }
            if frame == 71 {
                let audioTime = time - PlaybackLyricsTiming.presentationAdvance
                precondition(abs(rows[1].position.y - original[0]) < 0.001
                             && abs((4 - audioTime) - 0.05) < 1.0 / 120,
                             "The next row must arrive 50 ms before audio onset, including presentation advance")
            }
            if frame == 15 {
                let travel = zip(original, rows).map { ($0 - $1.position.y) / distance }
                precondition(travel[1] > travel[2] + 0.08 && travel[2] > travel[3] + 0.08,
                             "Following rows must visibly lag the reading row in sequence")
            }
            precondition(zip(rows, rows.dropFirst()).allSatisfy { $0.position.y < $1.position.y },
                         "Staggered rows must never cross")
        }
        precondition(starts.allSatisfy { $0 != nil }, "Every visible row must start its delayed roll")
        let measuredStarts = starts.map { $0! }
        for index in 1..<measuredStarts.count {
            let expected = max(0, Double(index) * 0.045 - 0.010)
            precondition(abs((measuredStarts[index] - measuredStarts[0]) - expected) <= 1.0 / 120 + 0.0001,
                         "Lyric starts must follow max(0, 45*n - 10) ms, within one display frame")
        }
        precondition(abs(rows[1].position.y - original[0]) < 0.01
                     && zip(original, rows).allSatisfy { abs($0 - $1.position.y - distance) < 0.01 },
                     "Every delayed row must settle at the final lyric geometry")
        time = 8 - 0.535
        canvas.displayFrame(at: began + 4)
        time += 0.565
        canvas.displayFrame(at: began + 4.565)
        precondition(rows[2].position.y > original[0] + 0.001,
                     "A later handoff must retain its final approach even with an older row still visible")
        time = PlaybackLyricsTiming.presentationTime(at: 8 - 0.05)
        canvas.displayFrame(at: began + 4.585)
        precondition(abs(rows[2].position.y - original[0]) < 0.001,
                     "Older visible rows must not consume the later lyric's 50 ms arrival reserve")
        canvas.configure(document: PlaybackLyricsDocument(lines), activeCue: 1, scrollCue: 1,
            canSeek: false, isPresented: true, reduceMotion: true, increasedContrast: false,
            seek: { _ in }, playbackTime: { time }, isPlaying: true)
        let reduced = rows.map(\.position.y)
        canvas.displayFrame(at: began + 6)
        precondition(zip(reduced, rows).allSatisfy { $0 == $1.position.y }, "Reduced motion must settle immediately")
        print("PASS fast-to-slow motion, 45*n - 10 ms row delays, row ordering, final geometry and reduced motion")
    }

    @MainActor private static func verifyPreparedContents() async {
        let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 300, height: 500))
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        defer { canvas.suspend(); window.close() }
        let document = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="0"><span begin="0" end="3">Easy 明日</span></p></div></body></tt>
        """)
        var time = 1.0
        canvas.configure(document: document, activeCue: 0, scrollCue: 0, canSeek: false, isPresented: true,
            reduceMotion: false, increasedContrast: false, seek: { _ in }, playbackTime: { time })
        canvas.layoutSubtreeIfNeeded()
        let row = canvas.layer!.sublayers!.first { $0.sublayers?.first is LyricsTextLayer }!
        let sharp = row.sublayers![0] as! LyricsTextLayer
        let soft = row.sublayers![1] as! LyricsTextLayer
        precondition(sharp.usesPreparedContents && !sharp.shouldRasterize && soft.isHidden,
                     "The reading row must use prepared ink without duplicate rasterization or hidden blur work")
        for _ in 0..<100 where sharp.contents == nil { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(sharp.contents != nil, "Asynchronous paint must publish visible contents")
        time = 2.5
        canvas.displayFrame(at: CACurrentMediaTime())
        // Replace an in-flight paint with a resize and an immediate rewind.
        canvas.frame.size.width = 260
        canvas.layoutSubtreeIfNeeded()
        time = 0.25
        canvas.displayFrame(at: CACurrentMediaTime())
        try? await Task.sleep(for: .milliseconds(200))
        let actual = sharp.contents as! CGImage
        let expected = sharp.rasterImage(scale: sharp.contentsScale)!
        precondition(actual.width == expected.width && actual.height == expected.height
                     && actual.dataProvider!.data! as Data == expected.dataProvider!.data! as Data,
                     "A coalesced paint must converge to the latest size and playback time")
        let shared = soft.contents as! CGImage
        precondition(shared === actual, "Sharp and soft layers must receive one shared bitmap")
        print("PASS asynchronous layer contents, shared bitmap, in-flight resize and rewind")
    }

    @MainActor private static func verifyViewportRefresh() {
        let lines = (0..<30).map { index in
            let start = index * 4
            return "<p begin=\"\(start)\"><span begin=\"\(start)\" end=\"\(Double(start) + 0.5)\">Ea</span><span begin=\"\(Double(start) + 0.5)\" end=\"\(start + 3)\">sy</span> <span begin=\"\(start)\" end=\"\(start + 3)\">明日</span></p>"
        }.joined()
        let document = PlaybackLyricsDocument("<tt xmlns=\"http://www.w3.org/ns/ttml\"><body><div>\(lines)</div></body></tt>")
        let canvas = PlaybackLyricsCanvas(frame: NSRect(x: 0, y: 0, width: 340, height: 300))
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        defer { canvas.suspend(); window.close() }
        var time = 0.5
        canvas.configure(document: document, activeCue: 0, scrollCue: 0, canSeek: true, isPresented: true,
            reduceMotion: true, increasedContrast: false, seek: { _ in }, playbackTime: { time })
        canvas.layoutSubtreeIfNeeded()
        let rows = canvas.layer!.sublayers!.filter { $0.sublayers?.first is LyricsTextLayer }
        let row = rows[5]
        let text = row.sublayers!.first as! LyricsTextLayer
        precondition(row.isHidden)
        let original = text.string as! NSAttributedString
        let timestamp = CACurrentMediaTime()
        // Freeze following before advancing the clock: paused seeks now
        // correctly reposition the reading anchor too.
        canvas.scroll(by: 1)
        time = 20.5
        canvas.displayFrame(at: timestamp)
        precondition(original.isEqual(to: text.string as! NSAttributedString),
                     "Offscreen word paint should be deferred")
        canvas.scroll(by: -row.position.y + 30)
        canvas.displayFrame(at: timestamp + 1 / 120)
        precondition(!row.isHidden)
        let sweep = (text.string as! NSAttributedString).attribute(
            NSAttributedString.Key("SpatialLyricsSweep"), at: 0, effectiveRange: nil) as! Double
        let layout = text.lyricLayout!
        let expectedSweep = layout.advance(in: NSRange(location: 0, length: 2))
            / layout.advance(in: NSRange(location: 0, length: 4))
        precondition(abs(sweep - expectedSweep) < 0.001, "A newly visible lyric must catch up to playback immediately")
        let phrase = (text.string as! NSAttributedString).attribute(
            NSAttributedString.Key("SpatialLyricsSweepRange"), at: 0, effectiveRange: nil) as! NSValue
        precondition(phrase.rangeValue == NSRange(location: 0, length: 4),
                     "Split Latin syllables must retain one shared brush and held-note clock")
        let visible = text.string as! NSAttributedString
        canvas.displayFrame(at: timestamp + 1)
        precondition(visible.isEqual(to: text.string as! NSAttributedString), "Paused lyric paint must remain stable")
        time = 20.25
        canvas.displayFrame(at: timestamp + 2)
        let rewound = (text.string as! NSAttributedString).attribute(
            NSAttributedString.Key("SpatialLyricsSweep"), at: 0, effectiveRange: nil) as! Double
        precondition(rewound < sweep, "Seeking backward must update cached word paint")
        let font = (text.string as! NSAttributedString).attribute(.font, at: 0, effectiveRange: nil) as! NSFont
        canvas.frame.size.width = 260
        canvas.layoutSubtreeIfNeeded()
        let resizedFont = (text.string as! NSAttributedString).attribute(.font, at: 0, effectiveRange: nil) as! NSFont
        precondition(resizedFont.pointSize < font.pointSize, "Resizing must invalidate cached fonts")
        print("PASS deferred offscreen paint, viewport re-entry, pause, backward seek and font resizing")
    }

    @MainActor private static func verifyGlyphInk() {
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
        precondition(before.count == 2 && after.count == 2, "Both lyric lines must draw independently")
        precondition(after[0].lowerBound == before[0].lowerBound - 4
                && after[0].upperBound == before[0].upperBound - 4 && after[1] == before[1],
                "A 2 pt word lift must move only that line upward, leaving the lower line's pixels fixed")
        print("PASS rendered word lift moves upward without moving the lower lyric line")
        text.addAttribute(.baselineOffset, value: 0.10, range: NSRange(location: 0, length: 4))
        let subpixelBefore = renderedPixels(text)
        text.addAttribute(.baselineOffset, value: 0.15, range: NSRange(location: 0, length: 4))
        let subpixelAfter = renderedPixels(text)
        precondition(subpixelBefore != subpixelAfter,
                "Tiny upward steps must render distinct pixels instead of snapping to the device-pixel grid")
        print("PASS subpixel character lift renders continuous movement below one device pixel")
        let restingBands = occupiedBands(text)
        text.addAttribute(NSAttributedString.Key("SpatialLyricsEmphasis"), value: 1.10,
            range: NSRange(location: 0, length: 1))
        let emphasizedBands = occupiedBands(text)
        precondition(emphasizedBands[0].lowerBound < restingBands[0].lowerBound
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
        precondition(!core.isEmpty && core.allSatisfy { haloPixels[$0] < 155 },
                "Preparing a halo must preserve the dim fill of unsung glyphs")
        precondition(stride(from: 3, to: dimPixels.count, by: 4).contains {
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
        precondition(expandedHalo.count > 100 && core.allSatisfy { bloomPixels[$0] < 155 },
                "The outer bloom must extend beyond the tight halo while preserving unsung glyph fill")
        print("PASS broad bloom renders independently of the tight text halo")

    }
}
