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
    private struct Line {
        let start: TimeInterval
        var text = ""
        var words: [PlaybackLyricsDocument.Cue.Word] = []
    }

    private var lines: [Line] = []
    private var line: Line?
    private var wordStart: TimeInterval?
    private var wordEnd: TimeInterval?
    private var wordText = ""
    private var ignoredRoleDepth = 0

    static func parse(_ source: String) -> [PlaybackLyricsDocument.Cue]? {
        guard let data = source.data(using: .utf8) else { return nil }
        let delegate = TTMLLyricsParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse(), !delegate.lines.isEmpty else { return nil }
        return delegate.lines.enumerated().map { index, line in
            let rawText = line.text.replacingOccurrences(of: #"\s+"#, with: " ",
                options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            let nsText = rawText as NSString
            let matches = (try? NSRegularExpression(pattern: #"\([^)]*\)|（[^）]*）"#))?
                .matches(in: rawText, range: NSRange(location: 0, length: nsText.length)) ?? []
            var subtitleParts: [String] = []
            var mainText = rawText
            for match in matches.reversed() {
                let full = nsText.substring(with: match.range)
                let content = String(full.dropFirst().dropLast())
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !content.isEmpty { subtitleParts.insert(content, at: 0) }
                if let range = Range(match.range, in: mainText) {
                    mainText.replaceSubrange(range, with: " ")
                }
            }
            mainText = mainText.replacingOccurrences(of: #"\s+"#, with: " ",
                options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            let subtitle = subtitleParts.joined(separator: " ")
            let subtitleFollowsMain = matches.first.map { first in
                let prefix = nsText.substring(to: first.range.location)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let suffix = nsText.substring(from: first.range.location)
                    .replacingOccurrences(of: #"\([^)]*\)|（[^）]*）"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return !prefix.isEmpty && suffix.isEmpty
            } ?? false

            var searchLocation = 0
            let words = line.words.map { word -> PlaybackLyricsDocument.Cue.Word in
                let range = nsText.range(of: word.text, options: [],
                    range: NSRange(location: min(searchLocation, nsText.length),
                                   length: max(0, nsText.length - min(searchLocation, nsText.length))))
                let isSublyric = range.location != NSNotFound
                    && matches.contains { NSLocationInRange(range.location, $0.range) }
                if range.location != NSNotFound { searchLocation = NSMaxRange(range) }
                let displayText = word.text.replacingOccurrences(of: #"[()（）]"#,
                    with: "", options: .regularExpression)
                return .init(text: displayText, start: word.start, end: word.end,
                             isSublyric: isSublyric)
            }.filter { !$0.text.isEmpty }
            return PlaybackLyricsDocument.Cue(id: index, time: line.start,
                text: mainText.isEmpty && subtitle.isEmpty ? rawText : mainText,
                subtitle: subtitle, subtitleFollowsMain: subtitleFollowsMain, words: words)
        }
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) {
        let name = Self.localName(elementName)
        if name == "p" {
            if let line { lines.append(line) }
            guard let start = Self.timestamp(attributes["begin"]) else { line = nil; return }
            line = Line(start: start)
            return
        }
        guard line != nil else { return }
        if name == "span", let role = attributes.first(where: { Self.localName($0.key) == "role" })?.value,
           role == "x-translation" || role == "x-roman" {
            ignoredRoleDepth += 1
        }
        guard ignoredRoleDepth == 0, name == "span",
              let start = Self.timestamp(attributes["begin"]),
              let end = Self.timestamp(attributes["end"]), end >= start else { return }
        wordStart = start
        wordEnd = end
        wordText = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard ignoredRoleDepth == 0, line != nil else { return }
        line?.text += string
        if wordStart != nil { wordText += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let name = Self.localName(elementName)
        if ignoredRoleDepth > 0 {
            if name == "span" { ignoredRoleDepth -= 1 }
            return
        }
        if name == "span", let start = wordStart, let end = wordEnd {
            let text = wordText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { line?.words.append(.init(text: text, start: start, end: end)) }
            wordStart = nil
            wordEnd = nil
            wordText = ""
        } else if name == "p", let line {
            lines.append(line)
            self.line = nil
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
