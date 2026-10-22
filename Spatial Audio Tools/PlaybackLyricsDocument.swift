import Foundation

enum PlaybackLyricsTiming {
    static let scrollPreDelay: TimeInterval = 1.40
    static let presentationAdvance: TimeInterval = 0.10
    static let arrivalReserve: TimeInterval = 0.05

    static func presentationTime(at playbackTime: TimeInterval) -> TimeInterval {
        playbackTime + presentationAdvance
    }
}

/// A line-based lyric timeline with optional TTML word timings.
struct PlaybackLyricsDocument: Sendable, Equatable {
    struct Cue: Identifiable, Sendable, Equatable {
        struct Word: Sendable, Equatable {
            let text: String
            let start: TimeInterval
            let end: TimeInterval
            var isSublyric = false
        }

        let id: Int
        let time: TimeInterval
        let text: String
        var subtitle = ""
        var subtitleFollowsMain = false
        var words: [Word] = []
        var end: TimeInterval? = nil
        var vocalEnd: TimeInterval? { (words.map(\.end) + [end].compactMap { $0 }).max() }
    }

    let cues: [Cue]
    let plainLines: [String]
    var productionCredits: [String] = []

    init(_ source: String) {
        if source.range(of: #"<\s*(?:[\w.-]+:)?tt(?:\s|>)"#,
                        options: .regularExpression) != nil,
           let parsed = TTMLLyricsParser.parse(source) {
            cues = parsed
            plainLines = []
            return
        }
        var entries: [(time: Double, text: String, order: Int)] = []
        var plain: [String] = []
        var continuation: [Int] = []
        var offset = 0.0
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{FEFF}", with: "").components(separatedBy: "\n")
        for line in lines {
            var remainder = line.trimmingCharacters(in: .whitespaces)
            if remainder.lowercased().hasPrefix("[offset:"), let end = remainder.firstIndex(of: "]") {
                let value = remainder[remainder.index(remainder.startIndex, offsetBy: 8)..<end]
                offset = (Double(value.trimmingCharacters(in: .whitespaces)) ?? 0) / 1000
                continue
            }
            if Self.isMetadata(remainder) { continue }
            var times: [Double] = []
            while remainder.first == "[", let end = remainder.firstIndex(of: "]"),
                  let time = Self.timestamp(String(remainder[remainder.index(after: remainder.startIndex)..<end])) {
                times.append(time)
                remainder = String(remainder[remainder.index(after: end)...]).trimmingCharacters(in: .whitespaces)
            }
            // Enhanced LRC word timestamps aren't displayed as lyric text.
            remainder = remainder.replacingOccurrences(of: #"<\d+(?::\d+){1,2}(?:[.,]\d+)?>"#,
                                                       with: "", options: .regularExpression)
            if !times.isEmpty {
                continuation = []
                for time in times {
                    continuation.append(entries.count)
                    entries.append((time, remainder, entries.count))
                }
            } else if !remainder.isEmpty {
                plain.append(remainder)
                // Untimed translations/continuations belong to the preceding cue.
                for index in continuation { entries[index].text += "\n" + remainder }
            }
        }
        // A positive LRC offset advances the lyric relative to the audio clock.
        let sorted = entries.sorted { $0.time == $1.time ? $0.order < $1.order : $0.time < $1.time }
        var grouped: [(time: Double, text: String)] = []
        for entry in sorted {
            let time = entry.time - offset
            if let last = grouped.last, abs(last.time - time) < 0.000_001 {
                if !entry.text.isEmpty && entry.text != last.text {
                    grouped[grouped.count - 1].text += (last.text.isEmpty ? "" : "\n") + entry.text
                }
            } else { grouped.append((time, entry.text)) }
        }
        cues = grouped.enumerated().map { Cue(id: $0.offset, time: $0.element.time, text: $0.element.text) }
        plainLines = plain
    }

    struct Interlude: Equatable {
        let start: TimeInterval
        let end: TimeInterval
        let previousIndex: Int
        let nextIndex: Int
        // Negative anchors distinguish a virtual pause row from real cues.
        var anchor: Int { -nextIndex - 2 }
    }

    /// Require an explicit vocal ending or blank timestamp. A long gap between
    /// LRC starts alone cannot distinguish a held note from instrumental music.
    var interludes: [Interlude] {
        var result: [Interlude] = []
        var previous: Int?
        var latestVocalEnd: TimeInterval = 0
        for (index, cue) in cues.enumerated() where !cue.text.isEmpty || !cue.subtitle.isEmpty {
            if let previous {
                let prior = cues[previous]
                let blankTime = previous + 1 < index ? cues[previous + 1].time : nil
                if let ending = prior.vocalEnd ?? blankTime {
                    let start = max(prior.time, ending, latestVocalEnd)
                    if cue.time - start >= 5 {
                        result.append(Interlude(start: start, end: cue.time,
                                                previousIndex: previous, nextIndex: index))
                    }
                }
            }
            latestVocalEnd = max(latestVocalEnd, cue.vocalEnd ?? cue.time)
            previous = index
        }
        return result
    }

    /// Binary search also handles backward seeks and explicit blank/interlude cues.
    func activeCueIndex(at seconds: TimeInterval) -> Int? {
        guard seconds.isFinite else { return nil }
        var lower = 0, upper = cues.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if cues[middle].time <= seconds { lower = middle + 1 } else { upper = middle }
        }
        return lower > 0 ? lower - 1 : nil
    }

    /// Starts moving a cue before its timestamp so it reaches the reading line
    /// just as the cue becomes active. This is the same pre-roll used by the
    /// lyric view; keeping it here makes seeking and playback use one timeline.
    func scrollCueIndex(at seconds: TimeInterval, preDelay: TimeInterval) -> Int? {
        guard seconds.isFinite, preDelay.isFinite, preDelay >= 0 else { return nil }
        return activeCueIndex(at: seconds + preDelay)
    }

    private static func timestamp(_ text: String) -> Double? {
        let parts = text.replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count),
              parts.dropLast().allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              let seconds = Double(parts.last!), seconds.isFinite, (0..<60).contains(seconds),
              let minutes = Double(parts[parts.count - 2]),
              parts.count == 2 || minutes < 60 else { return nil }
        let hours = parts.count == 3 ? Double(parts[0]) ?? 0 : 0
        let result = hours * 3600 + minutes * 60 + seconds
        return result.isFinite ? result : nil
    }

    private static func isMetadata(_ text: String) -> Bool {
        text.range(of: #"^\[(ar|ti|al|au|by|re|ve|length|id|tool|language):.*\]$"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }
}

private final class TTMLLyricsParser: NSObject, XMLParserDelegate {
    private struct Context: Equatable {
        var start: TimeInterval?
        var end: TimeInterval?
        var timingID: Int?
        var background = false
        var ignored = false
    }

    private struct Fragment {
        var text: String
        let context: Context
    }

    private struct Line {
        let start: TimeInterval
        let end: TimeInterval?
        var fragments: [Fragment] = []
    }

    private var lines: [Line] = []
    private var line: Line?
    private var contexts: [Context] = []
    private var nextTimingID = 0

    static func parse(_ source: String) -> [PlaybackLyricsDocument.Cue]? {
        guard let data = source.data(using: .utf8) else { return nil }
        let delegate = TTMLLyricsParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), !delegate.lines.isEmpty else { return nil }
        // Binary-search consumers require chronological cues and dense IDs.
        return delegate.lines.enumerated().sorted {
            $0.element.start == $1.element.start ? $0.offset < $1.offset : $0.element.start < $1.element.start
        }.enumerated().map { index, entry in
            makeCue(entry.element, id: index)
        }
    }

    private static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func makeCue(_ line: Line, id: Int) -> PlaybackLyricsDocument.Cue {
        let raw = line.fragments.map(\.text).joined()
        // Legacy TTML sometimes conveys backing vocals only through brackets.
        // Track matched pairs across span boundaries, without stripping literal
        // unmatched punctuation or guessing a word's position by its spelling.
        var stack: [(character: Character, location: Int)] = []
        var brackets: [NSRange] = []
        var offset = 0
        for character in raw {
            if character == "(" || character == "（" {
                stack.append((character, offset))
            } else if let opening = stack.last,
                      (opening.character == "(" && character == ")")
                        || (opening.character == "（" && character == "）") {
                brackets.append(NSRange(location: opening.location,
                    length: offset + String(character).utf16.count - opening.location))
                stack.removeLast()
            }
            offset += String(character).utf16.count
        }
        var main = "", subtitle = ""
        var runs: [Fragment] = []
        var lastBackground: Bool?
        offset = 0
        for fragment in line.fragments {
            for character in fragment.text {
                let inBrackets = brackets.contains { NSLocationInRange(offset, $0) }
                offset += String(character).utf16.count
                if inBrackets && "()（）".contains(character) { continue }
                var context = fragment.context
                context.background = context.background || inBrackets
                // Removing an inline backing voice must not concatenate two
                // main words; adjacent syllable spans still remain joined.
                if lastBackground != nil && lastBackground != context.background {
                    if context.background { subtitle += " " } else { main += " " }
                }
                if context.background { subtitle.append(character) } else { main.append(character) }
                if !character.isWhitespace { lastBackground = context.background }
                if runs.last?.context == context {
                    runs[runs.count - 1].text.append(character)
                } else {
                    runs.append(Fragment(text: String(character), context: context))
                }
            }
        }
        let words = runs.compactMap { run -> PlaybackLyricsDocument.Cue.Word? in
            let text = normalized(run.text)
            guard !text.isEmpty, run.context.timingID != nil,
                  let start = run.context.start, let end = run.context.end, end >= start else { return nil }
            return .init(text: text, start: start, end: end, isSublyric: run.context.background)
        }
        return .init(id: id, time: line.start, text: normalized(main), subtitle: normalized(subtitle),
                     subtitleFollowsMain: !normalized(main).isEmpty && lastBackground == true, words: words, end: line.end)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) {
        let name = Self.localName(elementName)
        if name == "p" {
            contexts = []
            guard let start = Self.timestamp(attributes["begin"]) else { line = nil; return }
            let end = Self.timestamp(attributes["end"])
                ?? Self.timestamp(attributes["dur"]).map { start + $0 }
            line = Line(start: start, end: end)
            contexts = [Context(start: start, end: end)]
            return
        }
        guard line != nil, var context = contexts.last else { return }
        let role = attributes.first { Self.localName($0.key) == "role" }?.value
        context.ignored = context.ignored || role == "x-translation" || role == "x-roman"
        context.background = context.background || role == "x-bg"
        if name == "span", attributes["begin"] != nil || attributes["end"] != nil || attributes["dur"] != nil {
            context.start = Self.timestamp(attributes["begin"]) ?? context.start
            context.end = Self.timestamp(attributes["end"])
                ?? Self.timestamp(attributes["dur"]).flatMap { duration in context.start.map { $0 + duration } }
                ?? context.end
            context.timingID = nextTimingID
            nextTimingID += 1
        }
        if context.background && context.timingID == nil && context.end != nil {
            context.timingID = nextTimingID
            nextTimingID += 1
        }
        contexts.append(context)
        if name == "br" { self.parser(parser, foundCharacters: " ") }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard line != nil, let context = contexts.last, !context.ignored else { return }
        if line?.fragments.last?.context == context {
            let index = line!.fragments.count - 1
            line!.fragments[index].text += string
        } else {
            line?.fragments.append(Fragment(text: string, context: context))
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        guard let line else { return }
        if Self.localName(elementName) == "p" {
            lines.append(line)
            self.line = nil
            contexts = []
        } else if contexts.count > 1 {
            contexts.removeLast()
        }
    }

    private static func localName(_ name: String) -> String {
        name.split(separator: ":").last.map(String.init) ?? name
    }

    private static func timestamp(_ raw: String?) -> TimeInterval? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if value.hasSuffix("s") {
            value.removeLast()
            guard let seconds = Double(value), seconds.isFinite, seconds >= 0 else { return nil }
            return seconds
        }
        if !value.contains(":"), let seconds = Double(value), seconds.isFinite, seconds >= 0 {
            return seconds
        }
        let parts = value.replacingOccurrences(of: ",", with: ".")
            .split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count),
              let seconds = Double(parts.last!), seconds.isFinite, (0..<60).contains(seconds),
              let minutes = Double(parts[parts.count - 2]), minutes >= 0,
              parts.count == 2 || minutes < 60 else { return nil }
        let hours = parts.count == 3 ? Double(parts[0]) ?? 0 : 0
        let result = hours * 3600 + minutes * 60 + seconds
        return result.isFinite ? result : nil
    }
}
