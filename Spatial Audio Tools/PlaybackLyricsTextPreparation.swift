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
    }

    let width: CGFloat
    let fontScale: CGFloat
    let mainText: String
    let mainLength: Int
    let subtitleRange: NSRange
    let template: NSAttributedString
    let mainPhrases: [Phrase]
    let subtitlePhrases: [Phrase]
    let subtitleEnd: TimeInterval?
    private static let tokenExpression = try! NSRegularExpression(pattern: #"\S+"#)

    init(cue: PlaybackLyricsDocument.Cue, width: CGFloat, subtitleGap: CGFloat, fontScale: CGFloat = 1) {
        self.width = width
        self.fontScale = fontScale
        mainText = cue.text.isEmpty && cue.subtitle.isEmpty ? "•••" : cue.text
        mainLength = mainText.utf16.count
        let subtitleSeparator = mainText.isEmpty ? "" : "\n"
        subtitleRange = NSRange(location: mainLength + subtitleSeparator.utf16.count,
                                length: cue.subtitle.utf16.count)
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
        if !cue.subtitle.isEmpty {
            let subtitleParagraph = paragraph.mutableCopy() as! NSMutableParagraphStyle
            subtitleParagraph.paragraphSpacingBefore = mainText.isEmpty ? 0 : subtitleGap
            text.append(NSAttributedString(string: subtitleSeparator + cue.subtitle, attributes: [
                .font: PlaybackLyricsTypography.font(pointSize: fontSize * 0.68),
                .paragraphStyle: subtitleParagraph
            ]))
            applyCJKFont(cue.subtitle, offset: subtitleRange.location, pointSize: fontSize * 0.58)
        }
        template = NSAttributedString(attributedString: text)
        mainPhrases = Self.phrases(text: mainText, words: cue.words.filter { !$0.isSublyric }, offset: 0)
        let subtitleWords = cue.words.filter(\.isSublyric)
        subtitlePhrases = Self.phrases(text: cue.subtitle, words: subtitleWords, offset: subtitleRange.location)
        subtitleEnd = subtitleWords.map(\.end).max()
    }

    private static func phrases(text: String, words: [PlaybackLyricsDocument.Cue.Word], offset: Int) -> [Phrase] {
        guard !words.isEmpty else { return [] }
        let source = text as NSString
        var searchLocation = 0
        var groups: [(range: NSRange, parts: [Part])] = []
        let tokens = tokenExpression.matches(in: text, range: NSRange(location: 0, length: source.length))
            .compactMap { token -> NSRange? in
            let local = token.range
            guard !source.substring(with: local).unicodeScalars.contains(where: PlaybackLyricsTypography.isCJK) else { return nil }
            return NSRange(location: offset + local.location, length: local.length)
        }
        for word in words {
            let local = source.range(of: word.text, options: [],
                range: NSRange(location: searchLocation, length: source.length - searchLocation))
            guard local.location != NSNotFound else { continue }
            searchLocation = NSMaxRange(local)
            let range = NSRange(location: offset + local.location, length: local.length)
            let part = Part(range: range, word: word)
            // Split Latin syllables (ea + sy) retain one lexical word clock.
            if let last = groups.last, tokens.contains(where: {
                NSIntersectionRange($0, last.range).length > 0 && NSIntersectionRange($0, range).length > 0
            }) {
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
            return Phrase(range: group.range, parts: group.parts, characters: characters,
                start: start, end: end,
                // A held lexical word can be split into several shorter
                // TTML syllables. Sum actual vocal time, excluding silent gaps.
                sustained: group.parts.reduce(0) { $0 + max(0, $1.word.end - $1.word.start) } >= 2)
        }
    }
}
