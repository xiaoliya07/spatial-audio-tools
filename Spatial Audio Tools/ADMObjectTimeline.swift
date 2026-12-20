import Foundation

struct ADMObjectPosition: Identifiable, Equatable, Sendable {
    static let lfeID = "ADMMonitor.LFE"
    let id: String
    let name: String
    /// ADM coordinates: X right, Y front, Z up. No speaker-grid scaling.
    let x: Double
    let y: Double
    let z: Double
    var level: Float = 1
    /// Unsmoothed, control-adjusted PCM peak and its smoothly gated visibility.
    /// Keeping these separate makes silent Renderer objects grey during release.
    var signalLevel: Float?
    var visibility: Float?
    var ordinal: Int = 0
    var sourceStream: String?
    var bedMuted = false
    /// Speaker matrices can span the full room, including below the listener
    /// in Person style. Atmos objects retain their existing upper-half mapping.
    var roomHeightIsAbsolute = false
    /// Normalized object extent: width (X), depth (Y), height (Z).
    /// Cartesian ADM 1 corresponds to Dolby's size 100; zero is a point source.
    var extent: SIMD3<Double> = .zero

    var matchesSpeakerBed: Bool {
        Self.bedCoordinates.contains {
            abs(x - $0.x) < 0.0001 && abs(y - $0.y) < 0.0001 && abs(z - $0.z) < 0.0001
        }
    }

    // ADM uses normalized coordinates; speaker positions use -100...100.
    private static let bedCoordinates: [SIMD3<Double>] = [
        .init(-1, 1, 0), .init(1, 1, 0), .init(0, 1, 0),
        .init(-1, 0, 0), .init(1, 0, 0), .init(-1, -1, 0), .init(1, -1, 0),
        .init(-1, 61.0 / 90.0, 0), .init(1, 61.0 / 90.0, 0),
        .init(-1, 1, 1), .init(1, 1, 1), .init(-1, 0, 1), .init(1, 0, 1),
        .init(-1, -1, 1), .init(1, -1, 1)
    ]

    static func speakerAbbreviation(_ name: String) -> String {
        let short = name.hasPrefix("RC_") ? String(name.dropFirst(3)) : name
        let aliases = ["RoomCentricLeft": "L", "RoomCentricRight": "R", "RoomCentricCenter": "C",
                       "RoomCentricLeftSurround": "Ls", "RoomCentricRightSurround": "Rs",
                       "RoomCentricLeftSideSurround": "Ls", "RoomCentricRightSideSurround": "Rs",
                       "RoomCentricLeftRearSurround": "Lrs", "RoomCentricRightRearSurround": "Rrs",
                       "RoomCentricLeftTopSurround": "Ltm", "RoomCentricRightTopSurround": "Rtm",
                       "FrontLeft": "L", "FrontRight": "R", "FrontCenter": "C", "ScreenLFE": "LFE",
                       "SideLeft": "Ls", "SideRight": "Rs", "RearLeft": "Lrs", "RearRight": "Rrs",
                       "TopFrontLeft": "Ltf", "TopFrontRight": "Rtf", "TopSideLeft": "Ltm", "TopSideRight": "Rtm",
                       "TopRearLeft": "Ltr", "TopRearRight": "Rtr", "WideLeft": "Lw", "WideRight": "Rw",
                       "Lss": "Ls", "Rss": "Rs", "Lts": "Ltm", "Rts": "Rtm",
                       "Tfl": "Ltf", "Tfr": "Rtf", "Tbl": "Ltr", "Tbr": "Rtr"]
        return aliases[short] ?? short
    }

    static func orderedBedChannels(_ channels: [Self]) -> [Self] {
        let order = ["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs", "Lw", "Rw",
                     "Ltf", "Rtf", "Ltm", "Rtm", "Ltr", "Rtr"]
        return channels.enumerated().sorted { a, b in
            let left = order.firstIndex(of: a.element.name) ?? order.count
            let right = order.firstIndex(of: b.element.name) ?? order.count
            return left == right ? a.offset < b.offset : left < right
        }.map(\.element)
    }
}

struct ADMObjectBlock: Sendable {
    let start: Double
    var duration: Double
    let interpolation: Double
    let x: Double
    let y: Double
    let z: Double
    var extent: SIMD3<Double> = .zero
}

struct ADMObjectTrack: Sendable {
    let id: String
    let name: String
    var blocks: [ADMObjectBlock]

    func position(at time: Double) -> ADMObjectPosition? {
        // Binary search also handles reverse seeking without retaining a cursor.
        var low = 0, high = blocks.count
        while low < high {
            let mid = (low + high) / 2
            if blocks[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        let index = low - 1, block = blocks[index]
        guard time < block.start + block.duration + 0.00002 else { return nil }
        let previous = index > 0 ? blocks[index - 1] : block
        let mix = block.interpolation > 0 ? min(1, max(0, (time - block.start) / block.interpolation)) : 1
        return ADMObjectPosition(id: id, name: name,
            x: previous.x + (block.x - previous.x) * mix,
            y: previous.y + (block.y - previous.y) * mix,
            z: previous.z + (block.z - previous.z) * mix,
            extent: previous.extent + (block.extent - previous.extent) * mix)
    }
}

struct ADMObjectTimeline: Sendable {
    var tracks: [ADMObjectTrack]
    var availableUntil: Double

    static func read(xml url: URL, sampleRate: Int = 0) throws -> Self {
        guard let stream = InputStream(url: url) else { throw CocoaError(.fileReadUnknown) }
        return try read(parser: XMLParser(stream: stream), sampleRate: sampleRate)
    }

    static func read(data: Data, includingSpeakers: Bool = false,
                     observing observer: XMLParserDelegate? = nil, sampleRate: Int = 0) throws -> Self {
        try read(parser: XMLParser(data: data), includingSpeakers: includingSpeakers, observing: observer, sampleRate: sampleRate)
    }

    private static func read(parser: XMLParser, includingSpeakers: Bool = false,
                             observing observer: XMLParserDelegate? = nil, sampleRate: Int = 0) throws -> Self {
        let delegate = ADMXMLReader()
        delegate.includingSpeakers = includingSpeakers
        delegate.observer = observer
        delegate.sampleRate = sampleRate
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), delegate.failure == nil else {
            throw delegate.failure ?? parser.parserError ?? CocoaError(.fileReadCorruptFile)
        }
        return Self(tracks: delegate.tracks, availableUntil: delegate.availableUntil)
    }
}

private final class ADMXMLReader: NSObject, XMLParserDelegate {
    var sampleRate = 0
    var includingSpeakers = false
    var observer: XMLParserDelegate?
    var tracks: [ADMObjectTrack] = []
    var availableUntil = 0.0
    var failure: Error?
    private var trackID: String?
    private var trackName = ""
    private var blocks: [ADMObjectBlock] = []
    private var inBlock = false
    private var start = 0.0, duration = Double.infinity, interpolation = Double.infinity
    private var coordinates: [String: Double] = [:]
    private var extent: SIMD3<Double> = .zero
    private var coordinate: String?
    private var text = ""
    private var capturesText = false
    private var jumpLength = 0.0

    private func localElementName(_ name: String) -> String {
        guard let separator = name.lastIndex(of: ":") else { return name }
        return String(name[name.index(after: separator)...])
    }

    static func time(_ value: String) -> Double? {
        guard let first = value.firstIndex(of: ":") else { return Double(value) }
        let minuteStart = value.index(after: first)
        guard let second = value[minuteStart...].firstIndex(of: ":"),
              !value[value.index(after: second)...].contains(":"),
              let hours = Double(value[..<first]),
              let minutes = Double(value[minuteStart..<second]) else { return Double(value) }
        let tail = value[value.index(after: second)...]
        if let dot = tail.firstIndex(of: "."), let separator = tail[tail.index(after: dot)...].firstIndex(of: "S") {
            let numeratorStart = tail.index(after: dot)
            let denominatorStart = tail.index(after: separator)
            guard !tail[denominatorStart...].contains("S"),
                  let seconds = Double(tail[..<dot]),
                  let numerator = Double(tail[numeratorStart..<separator]),
                  let denominator = Double(tail[denominatorStart...]), denominator > 0 else { return nil }
            return hours * 3600 + minutes * 60 + seconds + numerator / denominator
        }
        guard let seconds = Double(tail) else { return nil }
        return hours * 3600 + minutes * 60 + seconds
    }

    private var isDirectSpeaker = false

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        let element = localElementName(element)
        observer?.parser?(parser, didStartElement: element, namespaceURI: namespaceURI,
                          qualifiedName: qualifiedName, attributes: attributes)
        text = ""
        capturesText = inBlock && ["position", "jumpPosition", "width", "depth", "height", "speakerLabel"].contains(element)
        switch element {
        case "audioFormatExtended":
            if let value = attributes["availableUntil"], let time = Self.time(value) { availableUntil = time }
        case "audioProgramme":
            if let value = attributes["end"], let time = Self.time(value) { availableUntil = max(availableUntil, time) }
        case "audioChannelFormat":
            let kind = attributes["typeDefinition"] ?? attributes["typeString"] ?? ""
            isDirectSpeaker = kind == "DirectSpeakers" || attributes["typeLabel"] == "0001"
            trackID = kind == "Objects" || attributes["typeLabel"] == "0003" ||
                (includingSpeakers && (kind == "DirectSpeakers" || attributes["typeLabel"] == "0001"))
                ? attributes["audioChannelFormatID"] : nil
            trackName = attributes["audioChannelFormatName"] ?? trackID ?? ""
            blocks = []
        case "audioBlockFormat" where trackID != nil:
            inBlock = true
            start = Self.time(attributes["rtime"] ?? attributes["offset"] ?? "0") ?? .nan
            duration = attributes["duration"].map { Self.time($0) ?? .nan } ?? .infinity
            interpolation = duration
            coordinates = [:]
            extent = .zero
        case "position" where inBlock:
            coordinate = attributes["coordinate"]
        case "jumpPosition" where inBlock:
            let raw = attributes["interpolationLength"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            jumpLength = raw.map { Self.time($0) ?? .nan } ?? 0
            // Match ADMOptimizer for legacy JOC carriers. A valid 250-second
            // transition in a long ADM block remains in seconds.
            let rate = sampleRate > 0 ? sampleRate : (trackName.hasPrefix("OpenJOC") ? 48000 : 0)
            if raw == "250", duration < 250, rate > 0 {
                jumpLength = min(duration, 250 / Double(rate))
            }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        observer?.parser?(parser, foundCharacters: string)
        if capturesText { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        let element = localElementName(element)
        observer?.parser?(parser, didEndElement: element, namespaceURI: namespaceURI, qualifiedName: qualifiedName)
        let value = capturesText ? text.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        switch element {
        case "speakerLabel" where inBlock && isDirectSpeaker && !value.isEmpty:
            trackName = value
        case "position" where inBlock:
            if let coordinate, let number = Double(value), number.isFinite { coordinates[coordinate] = number }
            coordinate = nil
        case "jumpPosition" where inBlock:
            if value == "1" { interpolation = jumpLength }
        case "width" where inBlock, "depth" where inBlock, "height" where inBlock:
            guard let number = Double(value), number.isFinite, number >= 0 else {
                failure = NSError(domain: "ADM", code: 1, userInfo: [NSLocalizedDescriptionKey: "ADM 对象包含无效的尺寸。"])
                parser.abortParsing(); return
            }
            extent[element == "width" ? 0 : element == "depth" ? 1 : 2] = number
        case "audioBlockFormat" where inBlock:
            inBlock = false
            var x = coordinates["X"], y = coordinates["Y"], z = coordinates["Z"] ?? 0
            if x == nil || y == nil, let azimuth = coordinates["azimuth"] {
                let a = azimuth * .pi / 180, e = (coordinates["elevation"] ?? 0) * .pi / 180
                let d = coordinates["distance"] ?? 1
                x = -sin(a) * cos(e) * d; y = cos(a) * cos(e) * d; z = sin(e) * d
            }
            guard let x, let y, start.isFinite, start >= 0, duration > 0,
                  interpolation >= 0, x.isFinite, y.isFinite, z.isFinite else {
                failure = NSError(domain: "ADM", code: 1, userInfo: [NSLocalizedDescriptionKey: "ADM 对象包含无效的位置或时间。"])
                parser.abortParsing(); return
            }
            guard blocks.last.map({ $0.start <= start }) ?? true else {
                failure = CocoaError(.fileReadCorruptFile); parser.abortParsing(); return
            }
            // Spherical ADM expresses width/height in degrees rather than
            // Cartesian normalized units. Retain their full-spread proportions.
            if coordinates["X"] == nil && coordinates["azimuth"] != nil {
                extent.x /= 360
                extent.z /= 180
            }
            blocks.append(ADMObjectBlock(start: start, duration: duration, interpolation: interpolation,
                                         x: x, y: y, z: z, extent: extent))
            if duration.isFinite { availableUntil = max(availableUntil, start + duration) }
        case "audioChannelFormat":
            if let trackID, !blocks.isEmpty { tracks.append(.init(id: trackID, name: trackName, blocks: blocks)) }
            trackID = nil; blocks = []
        default: break
        }
        text = ""
        capturesText = false
    }
}
