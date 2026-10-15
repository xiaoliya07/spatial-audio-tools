import Foundation

/// An LRC timeline, independent of the audio/ADM decode pipeline.
struct PlaybackLyricsDocument: Sendable, Equatable {
    struct Cue: Identifiable, Sendable, Equatable {
        let id: Int
        let time: TimeInterval
        let text: String
    }

    let cues: [Cue]
    let plainLines: [String]

    init(_ source: String) {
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
