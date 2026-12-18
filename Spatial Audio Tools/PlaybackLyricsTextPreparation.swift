import AppKit

/// Text, font fallback and TTML token boundaries are independent of the frame clock.
/// Keep them with the row so animation only updates paint and motion attributes.
struct PlaybackLyricsTextPreparation {
    struct Part {
        let range: NSRange
        let word: PlaybackLyricsDocument.Cue.Word
    }

    struct Phrase {
        let range: NSRange
        let parts: [Part]
        let characters: [NSRange]
        let start: Double
        let end: Double
        let sustained: Bool

        func shifted(by offset: Int) -> Self {
            func shift(_ range: NSRange) -> NSRange {
                NSRange(location: range.location + offset, length: range.length)
            }
            return Self(range: shift(range), parts: parts.map { Part(range: shift($0.range), word: $0.word) },
                        characters: characters.map(shift), start: start, end: end, sustained: sustained)
        }
    }

    let width: CGFloat
    let fontScale: CGFloat
    let mainText: String
    let mainLength: Int
    let pronunciationRanges: [NSRange]
    let pronunciationPhrases: [Phrase]
    let annotationRange: NSRange
    let subtitleRange: NSRange
    let template: NSAttributedString
    let mainPhrases: [Phrase]
    let subtitlePhrases: [Phrase]
    let backgroundPronunciationPhrases: [Phrase]
    let subtitleEnd: TimeInterval?
    private static let tokenExpression = try! NSRegularExpression(pattern: #"\S+"#)

    init(cue: PlaybackLyricsDocument.Cue, width: CGFloat, subtitleGap: CGFloat, fontScale: CGFloat = 1, immersive: Bool = false) {
        self.width = width
        self.fontScale = fontScale
        mainText = cue.text.isEmpty && cue.subtitle.isEmpty ? "•••" : cue.text
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.lineBreakMode = .byWordWrapping
        let fontSize = PlaybackLyricsTypography.fontSize(for: width) * fontScale
        let text = NSMutableAttributedString(string: mainText, attributes: [
            .font: PlaybackLyricsTypography.font(pointSize: fontSize), .paragraphStyle: paragraph
        ])
        func applyCJKFont(_ value: String, offset: Int, pointSize: CGFloat) {
            let source = value as NSString
            let font = PlaybackLyricsTypography.font(pointSize: pointSize + 1, weight: 780)
            source.enumerateSubstrings(in: NSRange(location: 0, length: source.length),
                options: .byComposedCharacterSequences) { substring, range, _, _ in
                guard let substring,
                      substring.unicodeScalars.contains(where: PlaybackLyricsTypography.isCJK) else { return }
                text.addAttribute(.font, value: font,
                    range: NSRange(location: offset + range.location, length: range.length))
            }
        }
        applyCJKFont(mainText, offset: 0, pointSize: fontSize)
        let mainWords = cue.words.filter { !$0.isSublyric }
        let romanFont = PlaybackLyricsTypography.font(pointSize: fontSize * (immersive ? 0.52 : 0.60))
        let romanPhrases = Self.phrases(text: cue.pronunciation, words: cue.pronunciationWords, offset: 0, combineLatinSyllables: false)
        let originalPhrases = Self.phrases(text: mainText, words: mainWords, offset: 0, pronunciation: romanPhrases)
        let romanSource = cue.pronunciation as NSString
        let original = text.copy() as! NSAttributedString
        var romanRanges: [NSRange] = []
        var romanTiming: [Phrase] = []
        var mainTiming: [Phrase] = []
        // Kana tokens are often timed syllables. Romanization columns stretch
        // the original text, so keep the reading on a separate line.
        let containsKana = mainText.unicodeScalars.contains {
            (0x3041...0x30FF).contains($0.value) || (0xFF66...0xFF9F).contains($0.value)
        }
        if !containsKana, !mainText.contains("\n"), !cue.pronunciation.contains("\n"),
           let groups = Self.alignedGroups(original: original, main: originalPhrases,
                                          roman: romanSource, romanPhrases: romanPhrases,
                                          font: romanFont, width: width - 48) {
            text.mutableString.setString("")
            for group in groups {
                let isContinuation = text.length > 0
                if isContinuation { text.append(NSAttributedString(string: "\n", attributes: [.font: romanFont])) }
                let style = paragraph.mutableCopy() as! NSMutableParagraphStyle
                style.paragraphSpacingBefore = isContinuation ? 6 : 0
                var column: CGFloat = 0
                style.tabStops = group.dropLast().map { pair in
                    column += pair.width
                    return NSTextTab(textAlignment: .left, location: column)
                }
                let mainStart = text.length
                for (index, pair) in group.enumerated() {
                    if index > 0 { text.append(NSAttributedString(string: "\t", attributes: [.font: romanFont])) }
                    let offset = text.length - pair.original.location
                    text.append(original.attributedSubstring(from: pair.original))
                    mainTiming.append(pair.main.shifted(by: offset))
                }
                text.addAttribute(.paragraphStyle, value: style,
                                  range: NSRange(location: mainStart, length: text.length - mainStart))
                text.append(NSAttributedString(string: "\n", attributes: [.font: romanFont]))
                let start = text.length
                let romanStyle = style.mutableCopy() as! NSMutableParagraphStyle
                romanStyle.paragraphSpacingBefore = immersive ? 2 : 0
                for (index, pair) in group.enumerated() {
                    if index > 0 { text.append(NSAttributedString(string: "\t", attributes: [.font: romanFont])) }
                    guard let range = pair.roman else { continue }
                    let offset = text.length - range.location
                    text.append(NSAttributedString(string: romanSource.substring(with: range), attributes: [.font: romanFont]))
                    romanTiming += pair.pronunciation.map { $0.shifted(by: offset) }
                }
                let range = NSRange(location: start, length: text.length - start)
                text.addAttribute(.paragraphStyle, value: romanStyle, range: range)
                romanRanges.append(range)
            }
        } else {
            mainTiming = originalPhrases
        }
        mainLength = text.length
        // Some TTML stores a combined lead and backing translation on the cue.
        // Place it below both lyrics when the backing line has no separate translation.
        let combinedTranslation = !immersive && !cue.subtitle.isEmpty && cue.backgroundTranslation.isEmpty
            ? cue.translation : ""
        let leadTranslation = combinedTranslation.isEmpty ? cue.translation : ""
        for (annotation, isPronunciation) in [(cue.pronunciation, true), (leadTranslation, false)]
            where !annotation.isEmpty && (!isPronunciation || romanRanges.isEmpty) {
            let separator = text.length == 0 ? "" : "\n"
            let start = text.length + separator.utf16.count
            let annotationParagraph = paragraph.mutableCopy() as! NSMutableParagraphStyle
            if !separator.isEmpty {
                annotationParagraph.paragraphSpacingBefore = isPronunciation ? (immersive ? 2 : 0) : 7
            }
            if !separator.isEmpty {
                let precedingStyle = text.attributes(at: text.length - 1, effectiveRange: nil)
                text.append(NSAttributedString(string: separator, attributes: precedingStyle))
            }
            text.append(NSAttributedString(string: annotation, attributes: [
                .font: PlaybackLyricsTypography.font(pointSize: fontSize * (immersive ? 0.52 : 0.60)),
                .paragraphStyle: annotationParagraph
            ]))
            applyCJKFont(annotation, offset: start, pointSize: fontSize * (immersive ? 0.52 : 0.55))
            if isPronunciation {
                romanTiming = romanPhrases.map { $0.shifted(by: start) }
            }
        }
        annotationRange = NSRange(location: mainLength, length: text.length - mainLength)
        pronunciationRanges = romanRanges
        pronunciationPhrases = romanTiming
        let subtitleSeparator = text.length == 0 ? "" : "\n"
        subtitleRange = NSRange(location: text.length + subtitleSeparator.utf16.count,
                                length: cue.subtitle.utf16.count)
        if !cue.subtitle.isEmpty {
            let subtitleParagraph = paragraph.mutableCopy() as! NSMutableParagraphStyle
            subtitleParagraph.paragraphSpacingBefore = mainText.isEmpty ? 0
                : (immersive ? max(0, subtitleGap - 3) : subtitleGap)
            text.append(NSAttributedString(string: subtitleSeparator + cue.subtitle, attributes: [
                .font: PlaybackLyricsTypography.font(pointSize: fontSize * (immersive ? 0.63 : 0.68)),
                .paragraphStyle: subtitleParagraph
            ]))
            applyCJKFont(cue.subtitle, offset: subtitleRange.location, pointSize: fontSize * 0.58)
        }
        var backgroundTiming: [Phrase] = []
        let backgroundAnnotationFont = PlaybackLyricsTypography.font(pointSize: fontSize * (immersive ? 0.50 : 0.44))
        let subtitleTranslation = cue.backgroundTranslation.isEmpty ? combinedTranslation : cue.backgroundTranslation
        for (annotation, isPronunciation) in [(cue.backgroundPronunciation, true), (subtitleTranslation, false)]
            where !annotation.isEmpty {
            let start = text.length + 1
            let annotationStyle = paragraph.mutableCopy() as! NSMutableParagraphStyle
            annotationStyle.paragraphSpacingBefore = immersive ? 7 : 2
            text.append(NSAttributedString(string: "\n", attributes: [.font: backgroundAnnotationFont]))
            text.append(NSAttributedString(string: annotation, attributes: [
                .font: backgroundAnnotationFont, .paragraphStyle: annotationStyle
            ]))
            if isPronunciation {
                backgroundTiming = Self.phrases(text: annotation, words: cue.backgroundPronunciationWords,
                                                offset: start, combineLatinSyllables: false)
            }
        }
        backgroundPronunciationPhrases = backgroundTiming
        template = NSAttributedString(attributedString: text)
        mainPhrases = mainTiming
        let subtitleWords = cue.words.filter(\.isSublyric)
        subtitlePhrases = Self.phrases(text: cue.subtitle, words: subtitleWords, offset: subtitleRange.location)
        subtitleEnd = subtitleWords.map(\.end).max()
    }

    private struct AlignedPair {
        let original: NSRange
        let main: Phrase
        let roman: NSRange?
        let pronunciation: [Phrase]
        let width: CGFloat
    }

    private static func alignedGroups(original: NSAttributedString, main: [Phrase], roman: NSString,
                                      romanPhrases: [Phrase], font: NSFont, width: CGFloat) -> [[AlignedPair]]? {
        guard !main.isEmpty, !romanPhrases.isEmpty else { return nil }
        var matched: [[Phrase]] = Array(repeating: [], count: main.count)
        for phrase in romanPhrases {
            func overlap(_ original: Phrase) -> Double {
                min(phrase.end, original.end) - max(phrase.start, original.start)
            }
            guard let index = main.indices.max(by: { overlap(main[$0]) < overlap(main[$1]) }),
                  overlap(main[index]) > 0 else { return nil }
            matched[index].append(phrase)
        }
        var rows: [[AlignedPair]] = []
        var row: [AlignedPair] = []
        var rowWidth: CGFloat = 0
        var romanEnd = 0
        for (index, phrase) in main.enumerated() {
            let start = index == 0 ? 0 : phrase.range.location
            let end = index + 1 < main.count ? main[index + 1].range.location : original.length
            let originalRange = NSRange(location: start, length: end - start)
            let pronunciation = matched[index]
            var romanRange: NSRange?
            var romanWidth: CGFloat = 0
            if let first = pronunciation.first {
                guard first.range.location >= romanEnd else { return nil }
                let nextStart = matched[(index + 1)...].lazy.compactMap { $0.first?.range.location }.first ?? roman.length
                let start = romanEnd == 0 ? 0 : first.range.location
                romanEnd = nextStart
                let range = NSRange(location: start, length: romanEnd - start)
                romanRange = range
                romanWidth = (roman.substring(with: range) as NSString).size(withAttributes: [.font: font]).width
            }
            let originalWidth = original.attributedSubstring(from: originalRange).size().width
            let columnWidth = ceil(max(originalWidth, romanWidth)) + 5
            guard columnWidth <= width else { return nil }
            if rowWidth + columnWidth > width {
                rows.append(row)
                row = []
                rowWidth = 0
            }
            row.append(AlignedPair(original: originalRange, main: phrase, roman: romanRange,
                                   pronunciation: pronunciation, width: columnWidth))
            rowWidth += columnWidth
        }
        rows.append(row)
        return rows
    }

    private static func phrases(text: String, words: [PlaybackLyricsDocument.Cue.Word], offset: Int,
                                combineLatinSyllables: Bool = true, pronunciation: [Phrase] = []) -> [Phrase] {
        guard !words.isEmpty else { return [] }
        let source = text as NSString
        var searchLocation = 0
        var groups: [(range: NSRange, parts: [Part])] = []
        let tokens = tokenExpression.matches(in: text, range: NSRange(location: 0, length: source.length))
            .compactMap { token -> NSRange? in
            let local = token.range
            guard !source.substring(with: local).unicodeScalars.contains(where: {
                PlaybackLyricsTypography.isCJK($0) && !(0xAC00...0xD7A3).contains($0.value)
            }) else { return nil }
            return NSRange(location: offset + local.location, length: local.length)
        }
        for word in words {
            let local = source.range(of: word.text, options: [],
                range: NSRange(location: searchLocation, length: source.length - searchLocation))
            guard local.location != NSNotFound else { continue }
            searchLocation = NSMaxRange(local)
            let range = NSRange(location: offset + local.location, length: local.length)
            let part = Part(range: range, word: word)
            let sharesWord = groups.last.map { last in
                tokens.contains {
                    NSIntersectionRange($0, last.range).length > 0 && NSIntersectionRange($0, range).length > 0
                }
            } ?? false
            let sharesPronunciation = groups.last?.parts.last.map { previous in
                source.substring(with: local).unicodeScalars.contains(where: PlaybackLyricsTypography.isCJK)
                    && pronunciation.contains {
                        $0.start <= previous.word.start + 0.001 && $0.end >= word.end - 0.001
                    }
            } ?? false
            if combineLatinSyllables, let last = groups.last, sharesWord || sharesPronunciation {
                groups[groups.count - 1].range = NSUnionRange(last.range, range)
                groups[groups.count - 1].parts.append(part)
            } else {
                groups.append((range, [part]))
            }
        }
        return groups.map { group in
            let local = NSRange(location: group.range.location - offset, length: group.range.length)
            var location = group.range.location
            let characters = source.substring(with: local).map { character -> NSRange in
                let length = String(character).utf16.count
                defer { location += length }
                return NSRange(location: location, length: length)
            }
            let start = group.parts.map { $0.word.start }.min()!
            let end = group.parts.map { $0.word.end }.max()!
            // Count overlapping syllables once, and exclude rests.
            var coveredUntil = start
            var voiced = 0.0
            for part in group.parts.sorted(by: { $0.word.start < $1.word.start }) {
                voiced += max(0, part.word.end - max(coveredUntil, part.word.start))
                coveredUntil = max(coveredUntil, part.word.end)
            }
            return Phrase(range: group.range, parts: group.parts, characters: characters,
                start: start, end: end,
                sustained: voiced + 1e-9 >= 2.0)
        }
    }
}
