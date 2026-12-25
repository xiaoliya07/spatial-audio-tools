import AppKit
import QuartzCore
import SwiftUI

@main struct PlaybackVisualSmoke {
    @MainActor static func verifyShortHold(immersive: Bool, split: Bool = false) {
        let spans = split
            ? #"<span begin="0.45" end="0.85">el</span><span begin="0.85" end="2.45">se</span>"#
            : #"<span begin="0.45" end="2.45">loop,</span>"#
        let document = PlaybackLyricsDocument("""
        <tt><body><p begin="0" end="4"><span begin="0" end="0.45">a</span> \(spans)</p></body></tt>
        """)
        let canvas = PlaybackLyricsCanvas(frame: CGRect(x: 0, y: 0, width: 560, height: 600))
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        defer { canvas.suspend(); window.close() }
        var time = 0.0
        func lifts(_ t: Double) -> [Double] {
            time = PlaybackLyricsTiming.presentationTime(at: t)
            canvas.configure(document: document, activeCue: 0, scrollCue: 0, canSeek: true,
                isPresented: true, reduceMotion: false, increasedContrast: false, seek: { _ in },
                playbackTime: { time }, isPlaying: false, immersive: immersive)
            canvas.layoutSubtreeIfNeeded()
            canvas.displayFrame(at: CACurrentMediaTime())
            let row = canvas.layer!.sublayers!.first { $0.sublayers?.first is LyricsTextLayer }!
            let value = (row.sublayers!.first as! LyricsTextLayer).string as! NSAttributedString
            return (2...(split ? 5 : 6)).map { (value.attribute(.baselineOffset, at: $0, effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0 }
        }
        for instant in [0.10, 0.20, 0.34] {
            precondition(lifts(instant).allSatisfy { $0 == 0 }, "A future hold must stay on its baseline")
        }
        let early = lifts(0.4), middle = lifts(1.35), late = lifts(2.12), settled = lifts(3.1)
        precondition(early[0] > 0 && early[1] < early[0] && early.last! == 0)
        precondition(middle[0] > (immersive ? 3 : 1.3) && middle[0] > middle[2] && middle[2] > middle.last!)
        precondition(late[3] > late[0] && late.last! > late[0])
        precondition(settled.allSatisfy { abs($0 - settled[0]) < 0.01 })
        print("PASS short held word anticipates the brush and settles through trailing punctuation")
    }

    @MainActor static func verifyLyrics() {
        for (word, end, expected) in [
            ("else", "1.399", false), ("all", "1.999", false),
            ("all", "2.000", true), ("wonderstruck", "2.22", true)
        ] {
            let doc = PlaybackLyricsDocument("""
            <tt><body><p begin="0" end="3"><span begin="0" end="\(end)">\(word)</span></p></body></tt>
            """)
            let prepared = PlaybackLyricsTextPreparation(cue: doc.cues[0], width: 560, subtitleGap: 4)
            precondition(prepared.mainPhrases[0].sustained == expected)
        }
        verifyShortHold(immersive: false)
        verifyShortHold(immersive: true)
        verifyShortHold(immersive: false, split: true)
        verifyShortHold(immersive: true, split: true)
        let wrappedLead = NSAttributedString(string: "Tonight,\nyeah", attributes: [
            .font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.white
        ])
        let withBacking = NSMutableAttributedString(attributedString: wrappedLead)
        withBacking.append(NSAttributedString(string: "\nBacking vocal", attributes: [
            .font: NSFont.systemFont(ofSize: 20)
        ]))
        func renderedLead(using layout: NSAttributedString) -> Data? {
            let layer = LyricsTextLayer()
            layer.bounds = CGRect(x: 0, y: 0, width: 320, height: 200)
            layer.string = wrappedLead
            layer.lyricLayout = LyricsTextLayout(text: layout, width: 320)
            return layer.rasterImage(scale: 2)?.dataProvider?.data as Data?
        }
        let leadPixels = renderedLead(using: wrappedLead)
        precondition(leadPixels != nil && leadPixels == renderedLead(using: withBacking),
                     "The wrapped lead must survive removal of the backing paragraph")
        let duet = PlaybackLyricsDocument("""
        <tt xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><head><metadata>
        <ttm:agent xml:id="both" type="group"/>
        </metadata></head><body><div>
        <p begin="1" ttm:agent="both">Together</p>
        <p begin="2" ttm:agent="v1">First singer</p>
        <p begin="3" ttm:agent="v2">Second singer</p>
        <p begin="4" ttm:agent="v3">Third singer</p>
        <p begin="5" ttm:agent="v1">First singer returns</p>
        <p begin="6" ttm:agent="v1">First singer continues</p>
        </div></body></tt>
        """)
        precondition(duet.cues.map(\.alignsRight) == [false, false, true, false, true, true])
        let overlap = PlaybackLyricsDocument("""
        <tt xmlns:ttm="urn:ttm"><body><div>
        <p begin="0" end="3" ttm:agent="a">主唱</p>
        <p begin="1" end="4" ttm:agent="b">回应</p>
        <p begin="4" end="6" ttm:agent="b"><span ttm:role="x-bg">轻声<br/>回应</span></p>
        <p begin="6" end="9" ttm:agent="a"><span begin="6" end="7.3">to</span><span begin="6.5" end="7.7">night</span>
          <br/> <span begin="7.7" end="9">星光</span></p>
        </div></body></tt>
        """)
        precondition(overlap.cues[2].alignsRight && overlap.cues[2].subtitle == "轻声\n回应")
        let split = PlaybackLyricsTextPreparation(cue: overlap.cues[3], width: 430, subtitleGap: 4)
        precondition(split.mainText == "tonight\n星光" && split.mainPhrases.count == 2)
        precondition(!split.mainPhrases[0].sustained && split.mainPhrases[1].range.location == 8)
        precondition(LyricsTextLayout(text: split.template, width: 430).lines.count == 2)
        let duetText = NSAttributedString(string: duet.cues[2].text, attributes: [.font: NSFont.systemFont(ofSize: 30)])
        let rightLine = LyricsTextLayout(text: duetText, width: 430, alignsRight: true).lines[0]
        precondition(abs(rightLine.horizontalOffset + rightLine.caretOffsets.last! - 430) < 1)
        let wrappedDuet = NSAttributedString(string: "Pull up and I rip it up like ballet",
                                              attributes: [.font: NSFont.systemFont(ofSize: 30)])
        let wrappedRight = LyricsTextLayout(text: wrappedDuet, width: 325, alignsRight: true)
        precondition(wrappedRight.lines.count == 2 && wrappedRight.lines[1].horizontalOffset > wrappedRight.lines[0].horizontalOffset)
        let timedRomanization = PlaybackLyricsDocument("""
        <tt xmlns:itunes="urn:itunes"><head><metadata><itunes:transliterations>
        <itunes:transliteration><itunes:text for="L1"><span begin="1.1" end="1.8">mok so ril</span> <span begin="2.1" end="2.9">nat chu go</span></itunes:text></itunes:transliteration>
        </itunes:transliterations></metadata></head><body><div>
        <p begin="1" end="3" itunes:key="L1"><span begin="1" end="2">목소릴</span> <span begin="2" end="3">낮추고</span></p>
        </div></body></tt>
        """)
        let romanizedCue = timedRomanization.cues[0]
        let leadingBackingVocal = PlaybackLyricsDocument("""
        <tt xmlns:ttm="urn:ttm"><body><div>
        <p begin="1" end="4"><span ttm:role="x-bg" begin="1" end="2">Ah<span ttm:role="x-translation">啊</span></span><span begin="2" end="4">걱정 마</span></p>
        <p begin="5" end="6">(Oh)<span ttm:role="x-translation">哦</span></p>
        </div></body></tt>
        """)
        precondition(leadingBackingVocal.cues.map(\.leadsMainVocal) == [true, false, false])
        precondition(leadingBackingVocal.cues.map(\.time) == [1, 2, 5])
        precondition(leadingBackingVocal.cues[0].subtitle == "Ah"
            && leadingBackingVocal.cues[1].text == "걱정 마")
        for (index, expected) in [(0, "Ah\n啊"), (2, "Oh\n哦")] {
            let cue = leadingBackingVocal.cues[index]
            let prepared = PlaybackLyricsTextPreparation(cue: cue, width: 260, subtitleGap: 4)
            precondition(prepared.template.string == expected && cue.translation.isEmpty)
        }
        var splitSyllables = romanizedCue
        splitSyllables.words = [
            .init(text: "목", start: 1, end: 1.3),
            .init(text: "소", start: 1.3, end: 1.6),
            .init(text: "릴", start: 1.6, end: 2),
            .init(text: "낮추고", start: 2, end: 3)
        ]
        let grouped = PlaybackLyricsTextPreparation(cue: splitSyllables, width: 480, subtitleGap: 6)
        precondition(grouped.mainPhrases.map { $0.parts.count } == [3, 1])
        let prepared = PlaybackLyricsTextPreparation(cue: romanizedCue, width: 480, subtitleGap: 6, immersive: true)
        let aligned = LyricsTextLayout(text: prepared.template, width: 432)
        precondition(aligned.lines.count == 2 && prepared.pronunciationPhrases.map(\.start) == [1.1, 2.1])
        let rightRoman = LyricsTextLayout(text: prepared.template, width: 432, alignsRight: true,
                                          alignedPronunciation: prepared.pronunciationRanges)
        precondition(rightRoman.lines[0].horizontalOffset == rightRoman.lines[1].horizontalOffset)
        let originalColumn = prepared.mainPhrases[1].range.location - aligned.lines[0].range.location
        let romanizedColumn = prepared.pronunciationPhrases[1].range.location - aligned.lines[1].range.location
        precondition(abs(aligned.lines[0].caretOffsets[originalColumn] - aligned.lines[1].caretOffsets[romanizedColumn]) < 1)
        precondition(timedRomanization.showingAnnotations(translation: true, pronunciation: false)
            .cues[0].pronunciationWords.isEmpty)
        let duplicateAnnotations = PlaybackLyricsDocument("""
        <tt xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body>
        <p begin="1"><span begin="1" end="3">I'll be far away</span><span ttm:role="x-roman"><span begin="1" end="3">I’ll be far away</span></span><span ttm:role="x-translation">I'll be far away</span></p>
        <p begin="4">Life is 아름다운 갤럭시<span ttm:role="x-roman">Life is a reum da un gaelleoksi</span><span ttm:role="x-translation">Life is 美丽的银河</span></p>
        </body></tt>
        """)
        let english = duplicateAnnotations.cues[0]
        precondition(english.text == "I'll be far away" && english.words.count == 1)
        precondition(english.translation.isEmpty && english.pronunciation.isEmpty && english.pronunciationWords.isEmpty)
        let mixed = duplicateAnnotations.cues[1]
        precondition(!mixed.translation.isEmpty && !mixed.pronunciation.isEmpty)
        // A separate TTML paragraph containing only a backing vocal is the
        // real-world trigger: hiding it used to leave an entire empty row.
        let document = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
        <p begin="1"><span begin="1" end="2.5">알고 느껴 It's surreal</span></p>
        <p begin="2"><span begin="2" end="2.6">(Ah)</span></p>
        <p begin="3"><span begin="3" end="4">걱정 마</span></p>
        <p begin="4"><span begin="4" end="5">One shot, one kill</span></p>
        <p begin="5"><span begin="5" end="6">빗나갈 확률은 없으니</span></p>
        </div></body></tt>
        """)
        let control = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
        <p begin="1"><span begin="1" end="2.5">알고 느껴 It's surreal</span></p>
        <p begin="3"><span begin="3" end="4">걱정 마</span></p>
        <p begin="4"><span begin="4" end="5">One shot, one kill</span></p>
        <p begin="5"><span begin="5" end="6">빗나갈 확률은 없으니</span></p>
        </div></body></tt>
        """)
        for immersive in [false, true] {
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 430, height: 720),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let canvas = PlaybackLyricsCanvas(frame: CGRect(x: 0, y: 0, width: 430, height: 720))
            window.contentView = canvas
            var time = 0.5
            func layout(_ doc: PlaybackLyricsDocument) -> [CALayer] {
                canvas.configure(document: doc, activeCue: doc.activeCueIndex(at: time),
                    scrollCue: doc.scrollCueIndex(at: time, preDelay: 0), canSeek: true, isPresented: true,
                    reduceMotion: true, increasedContrast: false, seek: { _ in },
                    playbackTime: { time }, isPlaying: false, immersive: immersive)
                canvas.layoutSubtreeIfNeeded()
                canvas.displayFrame(at: CACurrentMediaTime())
                return canvas.layer!.sublayers!.filter { $0.sublayers?.first is LyricsTextLayer }
            }
            time = 2
            let singers = layout(overlap)
            precondition(singers[0].opacity == 1 && singers[1].opacity == 1)
            time = 3.2
            precondition(layout(overlap)[0].opacity < 0.7)
            for sample in [0.5, 4.2, 1.0, 4.8, 0.5] {
                time = sample
                let expected = layout(control)
                let expectedGap = expected[1].position.y - expected[0].position.y
                let actual = layout(document)
                let gap = actual[2].position.y - actual[0].position.y
                precondition(abs(gap - expectedGap) < 0.01,
                    "Hidden standalone parentheticals must take no row or gap, including backward seeks")
            }
            time = 2.1
            let visible = layout(document)
            let echo = visible[1].sublayers!.first as! LyricsTextLayer
            let text = echo.string as! NSAttributedString
            precondition(text.string == "Ah" && echo.lyricLayout!.lines.count == 1,
                         "Visible standalone parenthetical must have no leading empty line")
            let color = text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as! NSColor
            precondition(color.alphaComponent > 0 && visible[2].position.y > visible[1].position.y,
                         "Standalone backing vocal remains visible at its real timestamp")
            for sample in [4.2, 0.5, 2.1, 4.2] {
                time = sample
                let current = layout(document)
                let gap = current[2].position.y - current[1].position.y
                precondition(sample == 2.1 ? gap > 20 : abs(gap) < 0.01,
                             "The retained lyric rows must expand/collapse while the same song advances or rewinds")
            }
            canvas.suspend(); window.close()
        }
        print("PASS standalone parentheticals collapse before/after singing and backward seek in normal/immersive lyrics; active text has one line")
    }

    @MainActor static func verifyTimedBackgroundParsing() {
        let document = PlaybackLyricsDocument("""
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
          <body><div>
            <p begin="00:00:10.522" end="00:00:13.518">
              <span begin="10.522" end="10.716">Hello</span>
              <span ttm:role="x-bg">
                <span begin="11.724" end="11.894">(oh</span>
                <span begin="11.894" end="12.059"> yeah)</span>
              </span>
              <span begin="12.5" dur="0.8">world</span>
              <span ttm:role="x-translation"><span begin="10.5" end="12">ignored</span></span>
            </p>
            <p begin="2"><span begin="2" end="3">Earlier</span></p>
            <p begin="14">(Ah)</p>
          </div></body>
        </tt>
        """)
        precondition(document.cues.map(\.time) == [2, 10.522, 14],
                     "TTML cues sort chronologically before binary-search playback")
        let timed = document.cues[1]
        precondition(timed.text == "Hello world" && timed.subtitle == "oh yeah",
                     "Nested background roles and legacy literal parentheses render as secondary lyrics")
        precondition(timed.words.count == 4
            && timed.words[0] == .init(text: "Hello", start: 10.522, end: 10.716)
            && timed.words[1] == .init(text: "oh", start: 11.724, end: 11.894, isSublyric: true)
            && timed.words[2] == .init(text: "yeah", start: 11.894, end: 12.059, isSublyric: true)
            && timed.words[3] == .init(text: "world", start: 12.5, end: 13.3),
                     "Nested timed spans retain word clocks, background-vocal role and dur timing")
        let active = document.activeCueIndex(at: 11.8)
        precondition(active == 1 && document.cues[2].text.isEmpty
            && document.cues[2].subtitle == "Ah",
                     "Overlapping future cues and standalone parenthetical lines retain their content")
        let nested = PlaybackLyricsDocument("""
        <tt xmlns:ttm="urn:metadata"><body><div>
          <p begin="1" end="4"><span begin="1" end="4">ea<span>sy</span>!</span>
            <span ttm:role="x-translation"><span><span>翻译</span>不应泄露</span>尾巴</span>
            <span ttm:role="x-roman"><span>romanized</span> tail</span>
            <span ttm:role="x-bg">Echo</span></p>
          <p begin="5"><span begin="5" end="6">主（伴）尾</span></p>
          <p begin="7"><span begin="7" end="8">Unmatched (</span></p>
        </div></body></tt>
        """)
        precondition(nested.cues[0].text == "easy!" && nested.cues[0].subtitle == "Echo"
            && nested.cues[0].translation == "翻译不应泄露尾巴"
            && nested.cues[0].pronunciation == "romanized tail"
            && nested.cues[0].words == [.init(text: "easy!", start: 1, end: 4),
                .init(text: "Echo", start: 1, end: 4, isSublyric: true)],
                     "Untimed nested styling inherits one word clock; annotation roles preserve their entire subtree outside the sung text; x-bg needs no brackets")
        precondition(nested.cues[1].text == "主 尾" && nested.cues[1].subtitle == "伴"
            && nested.cues[1].words.map(\.isSublyric) == [false, true, false]
            && nested.cues[2].text == "Unmatched (",
                     "A single span may mix lead and backing voices; unmatched literal punctuation is retained")
        print("PASS nested TTML timings, overlapping parenthetical/background vocals, duration spans, translations and pronunciations, legacy brackets and chronological cue order")
    }

    @MainActor static func verifyImmersiveCurrentCueAlignment() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = PlaybackLyricsCanvas(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        window.contentView = canvas
        window.makeKeyAndOrderFront(nil)
        defer { canvas.suspend(); window.close() }

        let document = PlaybackLyricsDocument("[00:00]Current lyric\n[00:10]Upcoming lyric\n[00:20]Later lyric")
        let time = 9.6
        let activeCue = document.activeCueIndex(at: time)
        let scrollCue = document.scrollCueIndex(at: time, preDelay: 0.72)
        precondition(activeCue == 0 && scrollCue == 1,
                     "The fixture must reproduce an upcoming line arriving before the active lyric changes")

        func configure(immersive: Bool) -> [CALayer] {
            canvas.configure(document: document, activeCue: activeCue, scrollCue: scrollCue,
                canSeek: true, isPresented: true, reduceMotion: true, increasedContrast: false,
                seek: { _ in }, playbackTime: { time }, immersive: immersive)
            canvas.layoutSubtreeIfNeeded()
            canvas.displayFrame(at: CACurrentMediaTime())
            return canvas.layer!.sublayers!.filter { $0.sublayers?.first is LyricsTextLayer }
        }

        let immersiveRows = configure(immersive: true)
        let activeRow = immersiveRows[activeCue!]
        let activeFrame = activeRow.convert(activeRow.bounds, to: canvas.layer!)
        precondition(abs(activeFrame.midY - canvas.bounds.midY) < 1,
                     "Fullscreen must align the currently active lyric with the artwork centerline")
        let upcomingFrame = immersiveRows[scrollCue!].convert(immersiveRows[scrollCue!].bounds, to: canvas.layer!)
        precondition(abs(upcomingFrame.midY - canvas.bounds.midY) > 40,
                     "An early scroll cue must not displace the current fullscreen lyric")

        let ordinaryRows = configure(immersive: false)
        let normalHeaderInset = min(max(canvas.safeAreaInsets.top, 42), canvas.bounds.height * 0.20)
        let normalAnchor = normalHeaderInset + (canvas.bounds.height - normalHeaderInset) * 0.025
        precondition(abs(ordinaryRows[scrollCue!].position.y - normalAnchor) < 1,
                     "The regular lyrics inspector must preserve its early scroll cue")
        print("PASS fullscreen centers the active lyric while ordinary lyrics retain early scrolling")
    }

    @MainActor static func verifyOverlapAndPausedAnchor() {
        let document = PlaybackLyricsDocument("""
        <tt xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body><div>
        <p begin="1"><span begin="1" end="2">Lead</span>
          <span ttm:role="x-bg"><span begin="2" end="5">Echo</span></span></p>
        <p begin="3"><span begin="3" end="6">Next</span></p>
        <p begin="8"><span begin="8" end="9">Last</span></p>
        </div></body></tt>
        """)
        for immersive in [false, true] {
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 430, height: 720),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let canvas = PlaybackLyricsCanvas(frame: window.contentView!.bounds)
            window.contentView = canvas
            defer { canvas.suspend(); window.close() }
            var time = 1.8
            func sample(_ moment: Double) -> [CALayer] {
                time = moment
                canvas.configure(document: document, activeCue: document.activeCueIndex(at: time),
                    scrollCue: document.scrollCueIndex(at: time, preDelay: 1.4), canSeek: true,
                    isPresented: true, reduceMotion: true, increasedContrast: false, seek: { _ in },
                    playbackTime: { time }, isPlaying: false, immersive: immersive)
                canvas.layoutSubtreeIfNeeded()
                canvas.displayFrame(at: CACurrentMediaTime())
                return canvas.layer!.sublayers!.filter { $0.sublayers?.first is LyricsTextLayer }
            }
            let rows = sample(1.8)
            let firstPosition = rows[0].position.y
            _ = sample(1.9)
            precondition(abs(rows[0].position.y - firstPosition) < 0.01,
                         "Paused early scroll publications must not advance to the next lyric")
            _ = sample(3.5)
            precondition(rows[0].position.y >= 0 && rows[1].position.y < canvas.bounds.height,
                         "Keep echo and incoming voice visible")
            let sharp = rows[0].sublayers![0] as! LyricsTextLayer
            let text = sharp.string as! NSAttributedString
            let range = (text.string as NSString).range(of: "Echo")
            let color = text.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as! NSColor
            precondition(color.alphaComponent > 0.37 && sharp.opacity == 1,
                         "Overlapping backing vocals remain visible and sharp while the next lead sings")
            let children = canvas.accessibilityChildren() as! [NSAccessibilityElement]
            precondition(children[0].accessibilityLabel()!.contains("Echo"),
                         "VoiceOver must include backing vocals")
            _ = sample(5.8)
            precondition(!((rows[0].sublayers![0] as! LyricsTextLayer).string as! NSAttributedString).string.contains("Echo"),
                         "Completed backing vocals collapse after their own end and fade")
            _ = sample(3.5)
            precondition((sharp.string as! NSAttributedString).string.contains("Echo"),
                         "Backward seeks restore overlapping backing vocals")
        }
        print("PASS paused pre-roll anchor, overlapping backing-vocal lifetime, accessibility and backward seek")
    }

    @MainActor static func verifyLyricHistory() {
        let document = PlaybackLyricsDocument("""
        [00:00.00]First line
        [00:02.00]Second line
        [00:04.00]Current line
        [00:06.00]Next line
        [00:08.00]Last line
        """)
        for immersive in [false, true] {
            for reduceMotion in [false, true] {
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 430, height: 720),
                                      styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                let canvas = PlaybackLyricsCanvas(frame: CGRect(x: 0, y: 0, width: 430, height: 720))
                window.contentView = canvas
                var time = 4.2
                var soughtTime: Double?
                var timestamp = CACurrentMediaTime()
                func settle() {
                    for _ in 0..<20 {
                        timestamp += 0.1
                        canvas.displayFrame(at: timestamp)
                    }
                }
                for playing in [true, false] {
                    for sample in [4.2, 6.2, 1.0] {
                        time = sample
                        canvas.configure(document: document, activeCue: document.activeCueIndex(at: time),
                            scrollCue: document.scrollCueIndex(at: time, preDelay: 1),
                            canSeek: true, isPresented: true, reduceMotion: reduceMotion,
                            increasedContrast: false, seek: { soughtTime = $0 }, playbackTime: { time },
                            isPlaying: playing, immersive: immersive)
                        canvas.layoutSubtreeIfNeeded()
                        settle()
                        precondition(canvas.accessibilityChildren()?.count == document.cues.count,
                                     "All lyric history must remain available while playing, paused or seeking")
                        canvas.scroll(by: 300)
                        settle()
                        let rows = canvas.layer!.sublayers!.filter { $0.sublayers?.first is LyricsTextLayer }
                        precondition(rows.prefix(2).contains { !$0.isHidden },
                                     "Browsing must reveal completed lyrics in both presentations")
                        precondition(canvas.screenFrame(for: 0) != .zero && canvas.activateCue(0) && soughtTime == 0,
                                     "Completed lyrics must remain clickable for backward seeks")
                    }
                }
                canvas.suspend(); window.close()
            }
        }
        print("PASS complete lyric history remains visible when browsing and accessible for backward seeks, playing or paused, normal or immersive")
    }

    @MainActor static func verifyPhraseFloat() {
        for (fixture, spans) in [
            "<span begin=\"1\" end=\"3.2\">ea</span><span begin=\"3.2\" end=\"5\">sy</span>",
            "<span begin=\"1\" end=\"1.3\">ea</span><span begin=\"1.3\" end=\"5\">sy</span>",
            "<span begin=\"1\" end=\"5\">easy</span>",
            "<span begin=\"1\" end=\"2.8\">ea</span><span begin=\"2.8\" end=\"4.6\">s</span><span begin=\"4.6\" end=\"5\">y</span>",
            "<span begin=\"1\" end=\"5\">WiWi</span>",
            "<span begin=\"1\" end=\"5\">éasy</span>",
            "<span begin=\"1\" end=\"5\">长音漂浮</span>",
            "<span begin=\"1\" end=\"5\">长音easy</span>"
        ].enumerated() {
            let document = PlaybackLyricsDocument("""
            <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
            <p begin="1">\(spans)</p>
            </div></body></tt>
            """)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 430, height: 720),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let canvas = PlaybackLyricsCanvas(frame: CGRect(x: 0, y: 0, width: 430, height: 720))
            window.contentView = canvas
            var time = 1.5
            func sample(_ value: Double, reduced: Bool = false, snapshot: Bool = false) -> (NSAttributedString, CGRect) {
                time = value
                canvas.configure(document: document, activeCue: 0, scrollCue: 0,
                    canSeek: true, isPresented: true, reduceMotion: reduced,
                    increasedContrast: false, seek: { _ in }, playbackTime: { time }, isPlaying: false)
                canvas.layoutSubtreeIfNeeded()
                canvas.displayFrame(at: CACurrentMediaTime())
                let row = canvas.layer!.sublayers!.first { $0.sublayers?.first is LyricsTextLayer }!
                let layer = row.sublayers!.first as! LyricsTextLayer
                if let directory = ProcessInfo.processInfo.environment["LYRICS_MOTION_SNAPSHOT_DIR"], snapshot,
                   let image = layer.rasterImage(scale: 2),
                   let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                    let name = String(format: "float-%d-%05.2f.png", fixture, value)
                    try! png.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
                }
                return (layer.string as! NSAttributedString, layer.bounds)
            }
            func lifts(_ text: NSAttributedString) -> [Double] {
                (0..<text.length).map {
                    (text.attribute(.baselineOffset, at: $0, effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0
                }
            }
            let (early, bounds) = sample(1.5)
            let earlyLift = lifts(early)
            precondition(earlyLift.first! > earlyLift.last! && earlyLift.last! == 0,
                         "Held characters must rise in reading order, with future characters still at rest")
            let (held, heldBounds) = sample(2.8)
            precondition(bounds == heldBounds && early.string == held.string,
                         "Character motion must preserve text and wrapping")
            var location = 0
            let characters = held.string.map { character -> NSRange in
                let length = String(character).utf16.count
                defer { location += length }
                return NSRange(location: location, length: length)
            }
            let cadence = 4 / Double(characters.count + 1)
            let motionDuration = cadence * 2 + 0.28
            let reference = sample(1 + motionDuration * 0.3).0
            for (index, character) in characters.enumerated() {
                let onset = 1 + cadence * Double(index)
                let before = sample(onset).0
                precondition(lifts(before)[character.location] == 0,
                             "Each character must wait for its evenly spaced onset")
                let samePhase = sample(onset + motionDuration * 0.3).0
                precondition(abs(lifts(samePhase)[character.location] - lifts(reference)[0]) < 0.001,
                             "All characters must receive equal motion time regardless of width or TTML syllable duration")
                let middle = sample(onset + motionDuration * 0.78 * 0.5).0
                let middleDepth = (middle.attribute(NSAttributedString.Key("SpatialLyricsDepth"),
                    at: character.location, effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0
                let final = sample(onset + motionDuration * 0.78).0
                let finalDepth = (final.attribute(NSAttributedString.Key("SpatialLyricsDepth"),
                    at: character.location, effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0
                precondition(abs(middleDepth - 2) < 0.001 && abs(finalDepth - 1.3) < 0.001,
                             "Each character must move through z=0 pt, z=+2 pt, then hold at z=+1.3 pt")
            }
            for time in [1.1, 1.5, 2.8, 4.7, 5.1] {
                let text = sample(time).0
                let scales = (0..<text.length).map {
                    (text.attribute(NSAttributedString.Key("SpatialLyricsEmphasis"),
                                    at: $0, effectiveRange: nil) as! NSNumber).doubleValue
                }
                precondition(scales.allSatisfy { $0 >= 1 && $0 <= 1.0751 },
                             "Each held character must retain a subtle, bounded scale")
                for key in [NSAttributedString.Key.shadow, NSAttributedString.Key("SpatialLyricsBloom")] {
                    let shadows = (0..<text.length).map {
                        text.attribute(key, at: $0, effectiveRange: nil) as? NSShadow
                    }
                    let alphas = shadows.map { $0?.shadowColor?.alphaComponent ?? 0 }
                    let radii = shadows.map { $0?.shadowBlurRadius ?? 0 }
                    precondition(alphas.max()! - alphas.min()! < 0.001
                        && radii.max()! - radii.min()! < 0.001,
                                 "Brightness and bloom must breathe together across syllables and fallback fonts")
                }
                for character in characters {
                    for index in character.location..<NSMaxRange(character) {
                        let pivot = text.attribute(NSAttributedString.Key("SpatialLyricsEmphasisRange"),
                                                   at: index, effectiveRange: nil) as! NSValue
                        precondition(pivot.rangeValue == character,
                                     "Each grapheme must scale around its own center without splitting combining marks")
                        precondition(abs(lifts(text)[index] - lifts(text)[character.location]) < 0.001,
                                     "Combining marks must travel with their character")
                        precondition((text.attribute(NSAttributedString.Key("SpatialLyricsHorizontalOffset"),
                            at: index, effectiveRange: nil) as? NSNumber)?.doubleValue == 0,
                                     "Depth movement must not move the character horizontally")
                    }
                }
            }
            precondition(early.attribute(.shadow, at: 0, effectiveRange: nil) is NSShadow
                && held.attribute(.shadow, at: held.length - 1, effectiveRange: nil) is NSShadow,
                         "The accepted sustained-note halo must remain present")
            let settled = lifts(sample(5.5).0)
            precondition(settled.allSatisfy { abs($0 - 1.3) < 0.001 },
                         "Every held character must finish at the ordinary lyric rise of 1.3 pt")
            for instant in [5.1, 5.5, 8.0, 12.0] {
                precondition(zip(lifts(sample(instant).0), settled).allSatisfy { abs($0 - $1) < 0.001 },
                             "Raised characters must not fall back when the glow and scale finish")
            }
            let released = sample(8).0
            precondition((0..<released.length).allSatisfy {
                (released.attribute(NSAttributedString.Key("SpatialLyricsEmphasis"),
                    at: $0, effectiveRange: nil) as? NSNumber)?.doubleValue == 1
            }, "Completed long notes must release perspective scaling while retaining baseline rise")
            var previous = lifts(sample(0.9).0)
            for frame in 1...552 {
                let text = sample(0.9 + Double(frame) / 120).0
                let current = lifts(text)
                precondition(zip(current, previous).allSatisfy { abs($0 - $1) < 0.25 },
                             "Each character must rise smoothly at 120 Hz")
                precondition(zip(current, previous).allSatisfy { $0 >= $1 - 0.001 },
                             "A character must never drop after rising")
                previous = current
            }
            if ProcessInfo.processInfo.environment["LYRICS_MOTION_SNAPSHOT_DIR"] != nil {
                for frame in 0..<136 { _ = sample(1 + Double(frame) / 30, snapshot: true) }
            }
            precondition(lifts(sample(3.8, reduced: true).0).allSatisfy { $0 == 0 },
                         "Reduced motion must suppress each character's float")
            let reduced = sample(3.8, reduced: true).0
            precondition((0..<reduced.length).allSatisfy {
                (reduced.attribute(NSAttributedString.Key("SpatialLyricsEmphasis"),
                                   at: $0, effectiveRange: nil) as? NSNumber)?.doubleValue == 1
            }, "Reduced motion must also suppress character scaling")
            canvas.suspend(); window.close()
        }
        print("PASS held characters rise sequentially with equal motion clocks and hold their height after the note, including uneven syllables, different glyph widths, combining marks, CJK and mixed fonts; shared glow, wrapping and reduced motion retained")
    }

    @MainActor static func verifyInterludes() {
        let timed = PlaybackLyricsDocument("""
        <tt xmlns:ttm="urn:metadata"><body><div>
        <p begin="2"><span begin="2" end="4">Lead</span><span ttm:role="x-bg" begin="3" end="12">Echo</span></p>
        <p begin="5"><span begin="5" end="6">Short</span></p>
        <p begin="20"><span begin="20" end="22">Return</span></p>
        <p begin="24" end="26">Final</p>
        </div></body></tt>
        """)
        let blank = PlaybackLyricsDocument("[00:02]Verse\n[00:06]\n[00:08]\n[00:20]Return")
        precondition(timed.interludes.count == 1 && timed.interludes[0].start == 12,
                     "An earlier overlapping backing vocal must delay the instrumental interval")
        precondition(blank.interludes.count == 1 && blank.interludes[0].start == 6)
        precondition(PlaybackLyricsDocument("[00:02]Long note\n[00:20]Return").interludes.isEmpty,
                     "Unknown LRC endings must not truncate a long note")
        let paragraphTiming = PlaybackLyricsDocument("<tt><body><div><p begin='1' end='4'>Line</p><p begin='20'>Return</p></div></body></tt>")
        precondition(paragraphTiming.interludes.first?.start == 4,
                     "Paragraph-only TTML end times must also identify instrumental intervals")
        for immersive in [false, true] {
            for doc in [timed, blank] {
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 430, height: 720),
                                      styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                let canvas = PlaybackLyricsCanvas(frame: window.contentView!.bounds)
                window.contentView = canvas
                var time = 0.5
                func sample(_ moment: Double, playing: Bool = false, reduced: Bool = true) -> CALayer {
                    time = moment
                    canvas.configure(document: doc, activeCue: doc.activeCueIndex(at: time),
                        scrollCue: doc.scrollCueIndex(at: time, preDelay: 1.4), canSeek: true,
                        isPresented: true, reduceMotion: reduced, increasedContrast: false, seek: { _ in },
                        playbackTime: { time }, isPlaying: playing, immersive: immersive)
                    canvas.layoutSubtreeIfNeeded()
                    canvas.displayFrame(at: CACurrentMediaTime() + 1)
                    return canvas.layer!.sublayers!.first { $0.name == "lyricsIntro" }!
                }
                let intro = sample(0.5)
                precondition(!intro.isHidden && intro.sublayers?.count == 3)
                _ = sample(doc.interludes[0].start - 0.1)
                let beforeGap = canvas.layer!.sublayers!.filter { $0.sublayers?.first is LyricsTextLayer }
                let previousY = beforeGap[doc.interludes[0].previousIndex].position.y
                let nextY = beforeGap[doc.interludes[0].nextIndex].position.y
                for moment in [14.0, 21, 14, 3, 14] {
                    let dots = sample(moment)
                    precondition(dots.isHidden == (moment != 14), "Seek must recompute the instrumental indicator")
                    if moment == 14 {
                        let rows = canvas.layer!.sublayers!.filter { $0.sublayers?.first is LyricsTextLayer }
                        let next = rows[doc.interludes[0].nextIndex]
                        precondition(next.position.y >= dots.frame.maxY + 20,
                                     "Three dots need their own row above the returning vocal")
                        precondition(abs(next.position.y - nextY) < 1,
                                     "Upcoming vocals must stay in place through the instrumental gap")
                        precondition(rows[doc.interludes[0].previousIndex].position.y < previousY,
                                     "Completed vocals must retreat above the instrumental indicator")
                    }
                }
                precondition(sample(doc.interludes[0].start - 0.1).isHidden)
                let dots = sample(14, reduced: false)
                let gapRows = canvas.layer!.sublayers!.filter { $0.sublayers?.first is LyricsTextLayer }
                let interval = doc.interludes[0]
                let past = gapRows[interval.previousIndex]
                let future = gapRows[interval.nextIndex]
                precondition(past.position.y < previousY && future.position.y > nextY,
                             "Open the wait slot in both directions")
                if immersive {
                    precondition(future.opacity > past.opacity + 0.20,
                                 "Upcoming vocals should read more clearly than history")
                }
                let positions = dots.sublayers!.map(\.position)
                canvas.displayFrame(at: CACurrentMediaTime() + 10)
                precondition(dots.sublayers!.map(\.position) == positions,
                             "Paused wait animation must ignore wall-clock time")
                _ = sample(16, playing: true, reduced: false)
                precondition(dots.sublayers!.map(\.position) != positions,
                             "Playing interlude must reuse the intro breathing animation")
                _ = sample(16, playing: true)
                let rows = canvas.layer!.sublayers!.filter { $0.sublayers?.first is LyricsTextLayer }
                precondition(rows[doc.interludes[0].previousIndex].opacity < 0.7,
                             "Completed vocals must dim while the instrumental indicator is active")
                precondition(sample(19.8).isHidden, "Dots must dismiss for the next lyric's pre-roll")
                canvas.suspend(); window.close()
            }
        }
        print("PASS long interludes: explicit blanks, TTML endings, overlapping vocals, dedicated row, pause/seek and both lyric presentations")
    }

    @MainActor static func verifyBackground() async throws {
        let image = NSImage(size: CGSize(width: 100, height: 100), flipped: false) { rect in
            NSColor(srgbRed: 0.97, green: 0.02, blue: 0.69, alpha: 1).setFill(); rect.fill()
            NSColor(srgbRed: 0.96, green: 0.83, blue: 0.02, alpha: 1).setFill()
            CGRect(x: 0, y: 0, width: 100, height: 30).fill()
            return true
        }
        let palette = PlaybackArtworkPalette(image: image)
        let hues = palette.colors.map(\.hueComponent)
        precondition(hues.contains { $0 > 0.80 && $0 < 0.98 } && hues.contains { $0 > 0.06 && $0 < 0.20 },
                     "Complementary artwork colors must survive extraction instead of being averaged")
        let warmAndViolet = NSImage(size: CGSize(width: 100, height: 100), flipped: false) { rect in
            NSColor(srgbRed: 0.70, green: 0.36, blue: 0.20, alpha: 1).setFill(); rect.fill()
            NSColor(srgbRed: 0.48, green: 0.08, blue: 0.52, alpha: 1).setFill()
            CGRect(x: 0, y: 0, width: 100, height: 43).fill()
            return true
        }
        let warmAndVioletPalette = PlaybackArtworkPalette(image: warmAndViolet)
        precondition(warmAndVioletPalette.dynamicBackgroundColor.hueComponent > 0.72,
                     "A darker saturated secondary hue must ground the dynamic background")
        precondition(palette.colors.allSatisfy { PlaybackArtworkPalette.luminance($0) <= 0.191 })
        let gray = NSImage(size: CGSize(width: 100, height: 100), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill(); return true
        }
        precondition(PlaybackArtworkPalette(image: gray).colors.allSatisfy { $0.saturationComponent < 0.05 },
                     "Neutral artwork must not invent saturated colors")
        let transparent = NSImage(size: CGSize(width: 10, height: 10))
        precondition(PlaybackArtworkPalette(image: transparent).colors.count == 3)
        let pastel = NSImage(size: CGSize(width: 100, height: 100), flipped: false) { rect in
            NSColor(srgbRed: 0.97, green: 0.76, blue: 0.85, alpha: 1).setFill(); rect.fill()
            NSColor(srgbRed: 0.10, green: 0.55, blue: 0.95, alpha: 1).setFill()
            CGRect(x: 0, y: 0, width: 20, height: 100).fill()
            return true
        }
        let dominant = PlaybackArtworkPalette(image: pastel).colors[0]
        precondition(dominant.redComponent > dominant.blueComponent && dominant.blueComponent > dominant.greenComponent,
                     "A small saturated blue region must not displace the cover's majority pastel pink")
        let edgeCover = NSImage(size: CGSize(width: 100, height: 100), flipped: false) { rect in
            NSColor(srgbRed: 0.12, green: 0.48, blue: 0.36, alpha: 1).setFill(); rect.fill()
            NSColor.white.setFill()
            CGRect(x: 12, y: 12, width: 76, height: 76).fill()
            return true
        }
        let fieldColors = PlaybackArtworkPalette(image: edgeCover, fullWindow: true).colors
        precondition(fieldColors[0].greenComponent > fieldColors[0].redComponent &&
                     fieldColors.allSatisfy { PlaybackArtworkPalette.luminance($0) <= 0.151 })
        let actualImage = ProcessInfo.processInfo.environment["ARTWORK_SAMPLE_PATH"].flatMap(NSImage.init(contentsOfFile:)) ?? image
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1100, height: 720),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = PlaybackArtworkColorFieldView()
        window.contentView = view
        window.orderFront(nil)
        defer { view.stop(); window.close() }
        func configure(_ playing: Bool, motion: Bool = false, simple: Bool = false, empty: Bool = false) {
            view.configure(artwork: actualImage, isEmpty: empty, animating: playing,
                           reduceMotion: motion, simplified: simple, increasedContrast: false)
            view.layoutSubtreeIfNeeded()
            CATransaction.flush()
        }
        configure(true)
        try await Task.sleep(for: .milliseconds(150))
        let field = view.layer!.sublayers![0]
        let clouds = Array(field.sublayers!.dropFirst())
        let first = clouds[0].presentation()!.position
        let firstShape = clouds[0].presentation()!.transform
        let firstCenter = (clouds[0].presentation()! as! CAGradientLayer).startPoint
        try await Task.sleep(for: .milliseconds(250))
        precondition(clouds[0].presentation()!.position != first,
                     "Actual presentation layer must drift while playing")
        precondition(!CATransform3DEqualToTransform(clouds[0].presentation()!.transform, firstShape)
                     && (clouds[0].presentation()! as! CAGradientLayer).startPoint != firstCenter,
                     "Color regions must deform and flow, beyond translating a static gradient")
        configure(false)
        try await Task.sleep(for: .milliseconds(100))
        let frozen = clouds[0].presentation()!.position
        let frozenShape = clouds[0].presentation()!.transform
        let frozenCenter = (clouds[0].presentation()! as! CAGradientLayer).startPoint
        try await Task.sleep(for: .milliseconds(250))
        precondition(hypot(clouds[0].presentation()!.position.x - frozen.x,
                           clouds[0].presentation()!.position.y - frozen.y) < 0.01,
                     "Pause must freeze the current background frame")
        precondition(CATransform3DEqualToTransform(clouds[0].presentation()!.transform, frozenShape)
                     && (clouds[0].presentation()! as! CAGradientLayer).startPoint == frozenCenter,
                     "Pause must freeze deformation and gradient flow together")
        for (index, artwork) in [gray, pastel].enumerated() {
            view.configure(artwork: artwork, trackID: URL(fileURLWithPath: "/track-\(index).flac"),
                isEmpty: false, animating: false, reduceMotion: false, simplified: false, increasedContrast: false)
            CATransaction.flush()
            let base = field.sublayers![0] as! CAGradientLayer
            let expected = PlaybackArtworkPalette(image: artwork, fullWindow: true).dynamicBackgroundColor.cgColor
            precondition((base.colors as! [CGColor]).allSatisfy { $0 == expected },
                         "Paused track changes must immediately set the new target palette")
            try await Task.sleep(for: .milliseconds(700))
            precondition((base.presentation()!.colors as! [CGColor]).allSatisfy { $0 == expected },
                         "Paused artwork transitions must reach the target palette")
            precondition(clouds[0].presentation()!.position == frozen,
                         "Changing the artwork must not unfreeze paused motion")
        }
        configure(true)
        try await Task.sleep(for: .milliseconds(150))
        precondition(clouds[0].presentation()!.position != frozen,
                     "Resume must continue background motion")
        configure(true, motion: true)
        precondition(clouds.allSatisfy { $0.animationKeys()?.isEmpty ?? true })
        configure(true, simple: true)
        precondition(clouds.allSatisfy(\.isHidden) && field.speed == 1)
        configure(true, empty: true)
        precondition(clouds.allSatisfy { $0.animationKeys()?.isEmpty ?? true })
        configure(false)
        for size in [CGSize(width: 400, height: 900), CGSize(width: 1500, height: 600)] {
            window.setContentSize(size); view.layoutSubtreeIfNeeded()
            precondition(field.frame == view.bounds && field.sublayers![0].frame == field.bounds,
                         "Opaque color base must follow all window edges")
        }
        window.setContentSize(CGSize(width: 1100, height: 720)); view.layoutSubtreeIfNeeded()
        for appearance in [SwiftUI.ColorScheme.dark, .light] {
            view.configure(artwork: actualImage, isEmpty: false, animating: true,
                reduceMotion: false, simplified: false, increasedContrast: false, monitorAppearance: appearance)
            let base = field.sublayers![0] as! CAGradientLayer
            let expected = PlaybackArtworkPalette(image: actualImage).monitorBackground(for: appearance).cgColor
            precondition((base.colors as! [CGColor]).allSatisfy { $0 == expected },
                         "Monitor preview must use the same sRGB background as video export")
            precondition(clouds.allSatisfy { $0.isHidden && ($0.animationKeys()?.isEmpty ?? true) },
                         "Static monitor backgrounds must not add animated colors")
        }
        if let path = ProcessInfo.processInfo.environment["ARTWORK_SNAPSHOT_PATH"] {
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
        }
        window.contentView = nil
        precondition(clouds.allSatisfy { $0.animationKeys()?.isEmpty ?? true }, "Detached views must stop motion")
        print("PASS distinct artwork hues, neutral/empty fallback, native drift/deformation/flow, pause/resume, reduced motion/transparency, resizing and teardown")
    }

    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                verifyLyrics()
                verifyImmersiveCurrentCueAlignment()
                verifyTimedBackgroundParsing()
                verifyOverlapAndPausedAnchor()
                verifyLyricHistory()
                verifyPhraseFloat()
                verifyInterludes()
                try await verifyBackground()
            } catch { fatalError(String(describing: error)) }
            app.stop(nil)
            app.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
        app.run()
    }
}
